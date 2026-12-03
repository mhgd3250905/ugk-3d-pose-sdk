import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_trainer_runtime/src/platform/training_keep_alive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  final holds = <TrainingHold>[];
  final originalPlatformCheck = TrainingKeepAlive.isAndroid;

  setUp(() {
    calls.clear();
    TrainingKeepAlive.isAndroid = () => true;
    messenger.setMockMethodCallHandler(TrainingKeepAlive.channel, (call) async {
      calls.add(call);
      return true;
    });
  });

  tearDown(() {
    for (final hold in holds.reversed) {
      hold.release();
    }
    holds.clear();
    messenger.setMockMethodCallHandler(TrainingKeepAlive.channel, null);
    TrainingKeepAlive.isAndroid = originalPlatformCheck;
  });

  TrainingPlaybackNotice segment(
    int id, {
    int position = 0,
    bool paused = false,
  }) => TrainingPlaybackNotice(
    segmentId: id,
    title: 'Exercise $id',
    text: 'Exercise $id/2 · Set 1/1 · 10 sec',
    duration: const Duration(seconds: 10),
    position: Duration(seconds: position),
    paused: paused,
    previousLabel: 'Previous',
    pauseLabel: 'Pause',
    playLabel: 'Resume',
    nextLabel: 'Next',
    artworkKey: 'cover-$id',
  );

  TrainingHold begin({void Function(TrainingMediaControl)? onControl}) {
    final hold = TrainingHold.begin(
      const Duration(seconds: 20),
      mediaPlayback: true,
      playback: segment(1),
      onControl: onControl,
    );
    holds.add(hold);
    return hold;
  }

  Future<void> sendControl(TrainingHold hold, String command) async {
    await messenger.handlePlatformMessage(
      TrainingKeepAlive.channel.name,
      TrainingKeepAlive.channel.codec.encodeMethodCall(
        MethodCall('mediaControl', {
          'session': hold.session,
          'command': command,
        }),
      ),
      (_) {},
    );
  }

  Map<Object?, Object?> playbackOf(MethodCall call) {
    final args = call.arguments as Map<Object?, Object?>;
    return args['playback'] as Map<Object?, Object?>;
  }

  test(
    'publishes one clock anchor for each segment, pause, resume and jump',
    () async {
      final hold = begin();
      hold.updatePlayback(segment(1, position: 1));
      hold.updatePlayback(segment(1, position: 2));
      hold.updatePlayback(segment(2));
      hold.updatePlayback(segment(2, position: 2, paused: true));
      hold.updatePlayback(segment(2, position: 2, paused: true));
      hold.updatePlayback(segment(2, position: 2));
      hold.renew(const Duration(seconds: 20));
      hold.updatePlayback(segment(2), discontinuity: true);
      await pumpEventQueue();

      final initial = playbackOf(calls.first);
      expect(initial['revision'], 0);
      expect(initial['positionMs'], 0);
      final updates = [
        for (final call in calls.where((c) => c.method == 'setPlaybackState'))
          playbackOf(call),
      ];
      expect(updates.map((update) => update['revision']), [1, 2, 3, 4]);
      expect(updates.map((update) => update['positionMs']), [0, 2000, 2000, 0]);
      expect(updates.map((update) => update['paused']), [
        false,
        true,
        false,
        false,
      ]);
      final renewal = calls.lastWhere((call) => call.method == 'start');
      expect(playbackOf(renewal)['revision'], 3);
    },
  );

  test('only current segment artwork crosses the channel', () async {
    final hold = begin();
    hold.updatePlayback(segment(2));
    final cover = Uint8List.fromList([1, 2, 3]);
    hold.updateArtwork('cover-1', cover);
    hold.updateArtwork('cover-2', cover);
    await pumpEventQueue();

    final artwork = calls.where((call) => call.method == 'setArtwork').single;
    expect(artwork.arguments, {
      'session': hold.session,
      'artworkKey': 'cover-2',
      'artwork': cover,
    });
  });

  test('media controls go to the current owner and stop on release', () async {
    final controls = <TrainingMediaControl>[];
    final first = begin(
      onControl: (_) => fail('stale session handled a command'),
    );
    final second = begin(onControl: controls.add);
    await sendControl(first, 'next');
    await sendControl(second, 'previous');
    await sendControl(second, 'pause');
    await sendControl(second, 'resume');
    await sendControl(second, 'next');
    await sendControl(second, 'unknown');
    second.release();
    await sendControl(second, 'next');

    expect(controls, TrainingMediaControl.values);
  });

  test(
    'iOS toggles the current training through the shared media channel',
    () async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      TrainingKeepAlive.isAndroid = () => false;
      TrainingHold? hold;
      try {
        final controls = <TrainingMediaControl>[];
        final current = hold = begin(onControl: controls.add);
        expect(TrainingKeepAlive.supportsMediaControls, isTrue);
        expect(playbackOf(calls.single)['title'], 'Exercise 1');

        await sendControl(current, 'toggle');
        current.updatePlayback(segment(1, position: 2, paused: true));
        await sendControl(current, 'toggle');
        current.release();
        await sendControl(current, 'next');
        await pumpEventQueue();

        expect(controls, [
          TrainingMediaControl.pause,
          TrainingMediaControl.resume,
        ]);
        expect(calls.map((call) => call.method), [
          'start',
          'setPlaybackState',
          'stop',
        ]);
      } finally {
        hold?.release();
        debugDefaultTargetPlatformOverride = previousPlatform;
      }
    },
  );
}
