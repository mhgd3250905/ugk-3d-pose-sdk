import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_coach/ugk_coach.dart' as coach;
import 'package:ugk_trainer_runtime/ugk_trainer_runtime.dart';

class _Bundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage({})!;
    }
    return ByteData.sublistView(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
      ),
    );
  }
}

class _Repository implements CatalogMediaRepository {
  _Repository(this.catalog);
  @override
  final coach.PoseHubAppTestCatalog catalog;
  final requested = <(String path, String sha256)>[];
  @override
  Uri get mediaBaseUri => Uri.parse('file:///public-cache/');
  @override
  Future<Uri> ensureFile(coach.PoseHubPackFile file) {
    requested.add((file.path, file.sha256));
    return Completer<Uri>().future;
  }

  @override
  ValueListenable<CatalogMediaDownloadState> watchFile(
    coach.PoseHubPackFile file,
  ) => ValueNotifier(
    const CatalogMediaDownloadState(phase: CatalogMediaDownloadPhase.queued),
  );
  @override
  VoidCallback retainVideo(String actionId) => () {};
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Platform extends PackedAlphaPlatform {
  @override
  bool get isSupported => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late coach.PoseHubAppTestCatalog catalog;
  late coach.PoseHubPackAction squat;
  late coach.CoachActionScopeManifest scope;
  late TrainingLibraryConfig config;
  late _Repository repository;
  late TrainingMediaPolicy policy;
  setUpAll(() {
    final bytes = File(
      'test/fixtures/pose_hub/r2-v1/catalog.json',
    ).readAsBytesSync();
    catalog = coach.PoseHubAppTestCatalog.fromBytes(bytes);
    squat = catalog.tryGet('h-squat')!;
    scope = coach.CoachActionScopeManifest.fromCatalogBytes(
      appId: 'test',
      catalogBytes: bytes,
      allowedActionIds: ['h-squat'],
    );
  });
  setUp(() {
    config = TrainingLibraryConfig(scopeManifest: scope);
    repository = _Repository(catalog);
    policy = TrainingMediaPolicy(
      repository: repository,
      posterAssetRoot: 'public/',
    );
    UgkPackedAlphaVideo.debugPlatform = _Platform();
  });
  tearDown(() => UgkPackedAlphaVideo.debugPlatform = null);

  Future<void> mount(
    WidgetTester tester,
    Widget child, {
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: DefaultAssetBundle(bundle: _Bundle(), child: child),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  void expectRequests(List<coach.PoseHubPackFile> files) {
    expect(repository.requested, [
      for (final file in files) (file.path, file.sha256),
    ]);
  }

  test('library exposure uses the canonical scope manifest', () {
    expect(identical(config.scopeManifest, scope), isTrue);
    expect(config.actions(catalog).map((action) => action.id), ['h-squat']);
    expect(config.allowedActionIds.contains('supine-cross-demo'), isFalse);
  });

  testWidgets('public list uses the whitelist without requesting video', (
    tester,
  ) async {
    await mount(
      tester,
      TrainingLibraryPage(config: config, mediaPolicy: policy),
    );
    final grid = tester.widget<GridView>(
      find.byKey(const ValueKey('posehub-action-list')),
    );
    expect((grid.childrenDelegate as SliverChildBuilderDelegate).childCount, 1);
    final art = tester.widget<TrainingActionMedia>(
      find.byType(TrainingActionMedia),
    );
    expect(art.actionId, 'h-squat');
    expect(art.playing, isFalse);
    expectRequests([squat.thumbnail]);
  });

  testWidgets('self-test artwork preserves right-side mirroring', (
    tester,
  ) async {
    await mount(
      tester,
      TrainingLibraryActionArt(
        actionId: 'h-squat',
        config: config,
        mediaPolicy: policy,
        mirrored: true,
      ),
    );
    final transforms = tester.widgetList<Transform>(
      find.descendant(
        of: find.byType(TrainingActionMedia),
        matching: find.byType(Transform),
      ),
    );
    expect(
      transforms.any(
        (widget) =>
            widget.transform.entry(0, 0) == -1 &&
            widget.transform.entry(1, 1) == 1,
      ),
      isTrue,
    );
    expectRequests([squat.cover]);
  });

  testWidgets(
    'brand, copy and category order configure shared search and clear',
    (tester) async {
      config = TrainingLibraryConfig(
        scopeManifest: scope,
        brand: 'Example',
        categoryOrder: const ['拉伸放松', '力量'],
        strings: const TrainingLibraryStrings(
          title: 'Moves',
          all: 'Any',
          emptyTitle: 'No moves',
          clear: 'Reset',
        ),
      );
      await mount(
        tester,
        TrainingLibraryPage(config: config, mediaPolicy: policy),
      );
      expect(find.text('Example · Moves'), findsOneWidget);
      expect(find.text('Any'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('posehub-filter-button')));
      await tester.pumpAndSettle();
      final options = tester
          .widgetList<ChoiceChip>(
            find.descendant(
              of: find.byKey(const ValueKey('posehub-filter-section-类型')),
              matching: find.byType(ChoiceChip),
            ),
          )
          .toList();
      expect(options.map((chip) => (chip.label as Text).data), [
        'Any',
        '拉伸放松',
        '力量',
      ]);
      await tester.tap(find.byKey(const ValueKey('posehub-filter-apply')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('posehub-search')),
        '不存在动作',
      );
      await tester.pump();
      expect(find.text('No moves'), findsOneWidget);
      expect(find.byTooltip('Reset'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('posehub-search-clear')));
      await tester.pump();
      expect(find.byKey(const ValueKey('posehub-action-list')), findsOneWidget);
      expectRequests([squat.thumbnail, squat.thumbnail]);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      '${brightness.name} details request video only after explicit play',
      (tester) async {
        await mount(
          tester,
          Scaffold(
            body: TrainingLibraryDetail(
              action: catalog.tryGet('h-squat')!,
              config: config,
              mediaPolicy: policy,
            ),
          ),
          brightness: brightness,
        );
        expect(
          find.byKey(const ValueKey('library-detail-h-squat')),
          findsOneWidget,
        );
        expectRequests([squat.cover]);
        expect(
          tester
              .widget<TrainingActionMedia>(find.byType(TrainingActionMedia))
              .playing,
          isFalse,
        );
        await tester.tap(find.byKey(const ValueKey('library-detail-play')));
        await tester.pump();
        expectRequests([squat.cover, squat.video]);
        expect(
          tester
              .widget<TrainingActionMedia>(find.byType(TrainingActionMedia))
              .playing,
          isTrue,
        );
      },
    );
  }

  testWidgets('default SF detail does not add a start action', (tester) async {
    await mount(
      tester,
      Scaffold(
        body: TrainingLibraryDetail(
          action: catalog.tryGet('h-squat')!,
          config: config,
          mediaPolicy: policy,
        ),
      ),
    );
    expect(find.byKey(const ValueKey('library-detail-start')), findsNothing);
    expect(find.text('力量 · 入门 · 徒手'), findsOneWidget);
    expectRequests([squat.cover]);
  });

  testWidgets('a blocked action cannot start from shared detail', (
    tester,
  ) async {
    config = TrainingLibraryConfig(scopeManifest: scope, showStartAction: true);
    await mount(
      tester,
      Scaffold(
        body: TrainingLibraryDetail(
          action: catalog.tryGet('h-squat')!,
          config: config,
          mediaPolicy: policy,
          canStart: false,
        ),
      ),
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('library-detail-start')),
          )
          .onPressed,
      isNull,
    );
    expectRequests([squat.cover]);
  });

  testWidgets(
    'host display copy localizes detail without changing action data',
    (tester) async {
      final action = catalog.tryGet('h-squat')!;
      final originalName = action.nameZh;
      final originalDefinition = jsonEncode(action.raw);
      config = TrainingLibraryConfig(
        scopeManifest: scope,
        strings: TrainingLibraryStrings.forLanguage('en'),
        displayText: (id) => id == 'h-squat'
            ? const TrainingLibraryActionText(
                name: 'Bodyweight squat',
                metadata: 'Strength · Beginner · Bodyweight',
                muscles: 'Glutes and quads',
                cues: [
                  'Keep your feet planted.',
                  'Move within a comfortable range.',
                ],
                cautions: ['Stop if your knees hurt'],
              )
            : null,
      );
      await mount(
        tester,
        Scaffold(
          body: TrainingLibraryDetail(
            action: action,
            config: config,
            mediaPolicy: policy,
          ),
        ),
      );
      expect(find.text('Bodyweight squat'), findsOneWidget);
      expect(find.text('Strength · Beginner · Bodyweight'), findsOneWidget);
      expect(find.text('Glutes and quads'), findsOneWidget);
      expect(
        find.text('Keep your feet planted.\nMove within a comfortable range.'),
        findsOneWidget,
      );
      expect(find.textContaining('Stop if your knees hurt'), findsOneWidget);
      expect(find.text(originalName), findsNothing);
      expect(jsonEncode(action.raw), originalDefinition);
      expectRequests([squat.cover]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'partial display copy preserves catalogue fallback and scoped cards',
    (tester) async {
      config = TrainingLibraryConfig(
        scopeManifest: scope,
        displayText: (id) =>
            const TrainingLibraryActionText(name: 'Localized movement'),
      );
      await mount(
        tester,
        TrainingLibraryPage(config: config, mediaPolicy: policy),
      );
      expect(find.text('Localized movement'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('posehub-action-h-squat')),
        findsOneWidget,
      );
      expectRequests([squat.thumbnail]);
      await tester.enterText(
        find.byKey(const ValueKey('posehub-search')),
        'localized',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('posehub-action-h-squat')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('posehub-search')),
        'unmatched localized name',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('posehub-action-h-squat')),
        findsNothing,
      );
      await tester.enterText(
        find.byKey(const ValueKey('posehub-search')),
        catalog.tryGet('h-squat')!.nameZh,
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('posehub-action-h-squat')),
        findsOneWidget,
      );
      await mount(
        tester,
        Scaffold(
          body: TrainingLibraryDetail(
            action: catalog.tryGet('h-squat')!,
            config: config,
            mediaPolicy: policy,
          ),
        ),
      );
      expect(find.text('Localized movement'), findsOneWidget);
      expect(find.text('力量 · 入门 · 徒手'), findsOneWidget);
      expectRequests([squat.thumbnail, squat.thumbnail, squat.cover]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('detail start delegates to host after closing its sheet', (
    tester,
  ) async {
    config = TrainingLibraryConfig(scopeManifest: scope, showStartAction: true);
    final started = <String>[];
    var nativePlayerStarted = false;
    late BuildContext source;
    await mount(
      tester,
      Builder(
        builder: (context) {
          source = context;
          return const Scaffold(body: Text('library source'));
        },
      ),
    );
    final opened = TrainingLibraryDetails.open(
      source,
      actionId: 'h-squat',
      config: config,
      mediaPolicy: policy,
      onStart: (id) async {
        nativePlayerStarted = find.byType(TrainerPlayer).evaluate().isNotEmpty;
        started.add(id);
      },
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<RawImage>(
            find.descendant(
              of: find.byType(TrainingLibraryDetail),
              matching: find.byType(RawImage),
            ),
          )
          .any((image) => image.image != null),
      isTrue,
      reason: 'The detail uses the same decoded poster key as the launcher',
    );
    final start = find.byKey(const ValueKey('library-detail-start'));
    await tester.ensureVisible(start);
    await tester.pumpAndSettle();
    await tester.tap(start);
    await tester.pumpAndSettle();
    await opened;
    expect(started, ['h-squat']);
    expect(nativePlayerStarted, isFalse);
    expect(find.byType(TrainingLibraryDetail), findsNothing);
    expectRequests([squat.cover]);
  });

  for (final (scenario, lines, expected) in [
    (
      'punctuated cues keep the original full stops',
      ['脚掌贴地。', '膝盖对准脚尖。'],
      '脚掌贴地。\n膝盖对准脚尖。',
    ),
    ('unpunctuated cues stay unpunctuated', ['脚掌贴地', '膝盖对准脚尖'], '脚掌贴地\n膝盖对准脚尖'),
    ('a single cue has no trailing separator', ['脚掌贴地。'], '脚掌贴地。'),
  ]) {
    testWidgets('Chinese detail: $scenario', (tester) async {
      final pack = coach.PoseHubAppTestCatalog.fromBytes(
        utf8.encode(
          jsonEncode({
            ...catalog.raw,
            'actions': [
              for (final action in catalog.allActions)
                if (action.id == squat.id)
                  {
                    ...action.raw,
                    'cues': {'zh': lines},
                  }
                else
                  action.raw,
            ],
          }),
        ),
      );
      await mount(
        tester,
        Scaffold(
          body: TrainingLibraryDetail(
            action: pack.tryGet(squat.id)!,
            config: config,
            mediaPolicy: policy,
          ),
        ),
      );
      expect(find.text(expected), findsOneWidget);
      expectRequests([squat.cover]);
    });
  }
}
