import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_trainer/ugk_trainer.dart';

import 'support.dart';

void main() {
  testWidgets('preview with no playable drills never starts or saves', (
    tester,
  ) async {
    final saved = <SessionResult>[];
    final completed = <SessionResult>[];
    final popped = <SessionResult?>[];
    var starts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await Navigator.of(context).push<SessionResult>(
                MaterialPageRoute(
                  builder: (_) => TrainerPlayer(
                    plan: planOf([timed('missing', 3)]),
                    drillOf: (_) => null,
                    strings: TrainerStrings.en(),
                    startMode: TrainerStartMode.preview,
                    keepAlive: false,
                    onStartTraining: () => starts++,
                    onFinished: (result) async => saved.add(result),
                    onCompleted: (result) async => completed.add(result),
                  ),
                ),
              );
              popped.add(result);
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.text(TrainerStrings.en().mediaUnavailable), findsOneWidget);
    expect(find.byKey(const ValueKey('start-training')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('close')));
    await tester.pumpAndSettle();
    expect(popped, [null]);
    expect(starts, 0);
    expect(saved, isEmpty);
    expect(completed, isEmpty);
  });

  Future<List<SessionResult>> mountSlowClock(WidgetTester tester) async {
    final saved = <SessionResult>[];
    await tester.pumpWidget(
      MaterialApp(
        home: TrainerPlayer(
          plan: planOf([timed('a', 3)]),
          drillOf: (id) => TrainerDrill(id: id, name: 'Demo'),
          strings: TrainerStrings.en(),
          prepSeconds: 2,
          tick: const Duration(seconds: 30),
          keepAlive: false,
          mediaBuilder: (_, _) => const SizedBox.shrink(),
          onFinished: (result) async => saved.add(result),
        ),
      ),
    );
    return saved;
  }

  testWidgets('a late timer callback cannot inflate active training time', (
    tester,
  ) async {
    final saved = await mountSlowClock(tester);
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(saved.single.activeSeconds, 5);
    expect(saved.single.workSeconds, 3);
    expect(saved.single.full, isTrue);
  });

  testWidgets(
    'removing a finished route before its next tick saves the endpoint',
    (tester) async {
      final saved = await mountSlowClock(tester);
      await tester.pump(const Duration(seconds: 12));
      expect(saved, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(saved.single.activeSeconds, 5);
      expect(saved.single.endedEarly, isFalse);
    },
  );

  testWidgets('removing a running route saves the actual early exit time', (
    tester,
  ) async {
    final saved = await mountSlowClock(tester);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(saved.single.activeSeconds, 4);
    expect(saved.single.workSeconds, 2);
    expect(saved.single.endedEarly, isTrue);
  });
}
