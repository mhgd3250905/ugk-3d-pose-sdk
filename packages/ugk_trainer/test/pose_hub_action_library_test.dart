import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_coach/ugk_coach.dart';
import 'package:ugk_trainer/engine.dart' as engine;
import 'package:ugk_trainer/ugk_trainer.dart';

const _bundledRoot =
    'assets/pose_hub/app-pack-${PoseHubActionLibrary.packVersion}/';

class _PackBundle extends CachingAssetBundle {
  _PackBundle({
    this.corrupt = false,
    this.catalogBytes,
    this.extraFiles = const {},
  });
  final bool corrupt;
  final List<int>? catalogBytes;
  final Map<String, List<int>> extraFiles;
  @override
  Future<ByteData> load(String key) async {
    final path = key.replaceFirst('packages/ugk_trainer/', '');
    final rootCatalog =
        key.endsWith('/catalog.json') && !key.endsWith('/catalog/catalog.json');
    final provided = rootCatalog ? catalogBytes : extraFiles[key];
    final data = provided != null
        ? Uint8List.fromList(provided)
        : await File(path).readAsBytes();
    if (corrupt && rootCatalog) {
      data[0] = 0;
    }
    return ByteData.sublistView(data);
  }
}

Map<String, Object?> _futureRelease() {
  final data =
      jsonDecode(File('${_bundledRoot}catalog.json').readAsStringSync())
          as Map<String, Object?>;
  const version = 'app-pack-r2-v999';
  const prefix = 'pack/r2-v999/';
  data['pack'] = 'r2-v999';
  const base = 'https://media.uuugk.win/$prefix';
  var files = 0;
  var bytes = 0;
  for (final raw in data['actions']! as List<Object?>) {
    final action = raw! as Map<String, Object?>;
    for (final value in (action['files']! as Map<String, Object?>).values) {
      final file = value! as Map<String, Object?>;
      final name = (file['path']! as String).split('/').last;
      file['assetName'] = name;
      file['downloadUrl'] = '$base${file['path']}';
      files++;
      bytes += file['bytes']! as int;
    }
  }
  data['mediaDistribution'] = {
    'version': version,
    'kind': 'r2-objects@1',
    'baseUrl': base,
    'pathRule': 'relative-path',
    'objectKeyPrefix': prefix,
    'mediaFiles': files,
    'mediaBytes': bytes,
  };
  return data;
}

class _PracticeGuideSource extends engine.ManifestVoiceSource {
  _PracticeGuideSource(this.action) : super({}, {}, {}, {});

  final PoseHubPackAction action;

  @override
  PoseHubVoiceGuide? voiceGuide(String exerciseId) => action.voiceGuide;

  @override
  int? sideSwitchSecondsFor(String exerciseId) => action.sideSwitchSeconds;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PoseHubAppTestCatalog catalog;
  setUpAll(() async {
    catalog = await PoseHubActionLibrary.load(bundle: _PackBundle());
  });

  test('bundled metadata keeps the declared shared media root', () {
    expect(catalog.raw['pack'], PoseHubActionLibrary.packVersion);
    expect(
      PoseHubActionLibrary.mediaReleaseBaseUri,
      'https://media.uuugk.win/pack/r2-v1/',
    );
    expect(
      PoseHubActionLibrary.mediaBaseUriFor(catalog).toString(),
      PoseHubActionLibrary.mediaReleaseBaseUri,
    );
    expect(
      PoseHubActionLibrary.catalogDownloadUri,
      'https://media.uuugk.win/pack/${PoseHubActionLibrary.packVersion}/catalog.json',
    );
  });

  test(
    'bundled audit digest records this release without gating future data',
    () async {
      final source = await File('${_bundledRoot}catalog.json').readAsBytes();
      expect(
        sha256.convert(source).toString(),
        PoseHubActionLibrary.catalogSha256,
      );
    },
  );

  test('bundled r2-v46 catalogue has 588 entries and 587 training actions', () {
    expect(catalog.raw['pack'], 'r2-v46');
    expect(catalog.allActions, hasLength(588));
    expect(catalog.semanticCompleteActions, hasLength(587));
    expect(
      catalog.allActions.where((a) => a.availableForTraining),
      hasLength(587),
    );
    expect(catalog.pendingActions.map((a) => a.id), ['breaking-airflare']);
    expect(
      catalog.allActions.map((a) => a.id).toSet(),
      hasLength(catalog.allActions.length),
    );
    for (final action in catalog.allActions) {
      expect(catalog.tryGet(action.id), same(action));
      for (final file in [action.video, action.cover, action.thumbnail]) {
        expect(
          file.resolve(Uri.parse('https://example.test/pack/')).path,
          '/pack/${file.path}',
        );
        expect(file.bytes, greaterThan(0));
      }
    }
    final ai = catalog.toAiCatalog();
    expect(ai.drills, hasLength(catalog.semanticCompleteActions.length));
    expect(ai['breaking-airflare'], isNull);
  });

  test(
    'bundled name recordings cover 491 trainable actions in both languages',
    () async {
      const root =
          '${TrainerRuntimeAssets.runtimePrefix}assets/catalog_voice_names';
      const manifestAsset = '$root/manifest.json';
      final manifest = jsonDecode(
        await rootBundle.loadString(manifestAsset),
      ) as Map<String, Object?>;
      expect(manifest['pack'], PoseHubActionLibrary.packVersion);
      expect(manifest['catalogSha256'], PoseHubActionLibrary.catalogSha256);
      final voices = engine.CatalogVoiceIndex.fromCatalogJson(catalog.raw);
      final names = engine.ManifestVoiceSource.fromJson(manifest, root: root);
      bool hasName(String id, String lang) {
        final clip = voices.clip(id, 'name', lang);
        return clip != null && names.has('name.${clip.sha256}', lang: lang);
      }

      final actions = catalog.allActions.where(
        (action) => action.availableForTraining,
      );
      final nameHits = [
        for (final action in actions)
          for (final lang in ['zh', 'en'])
            if (hasName(action.id, lang)) (action.id, lang),
      ];
      expect(nameHits, hasLength(982));
      expect(
        actions.where(
          (action) => hasName(action.id, 'zh') && hasName(action.id, 'en'),
        ),
        hasLength(491),
      );
    },
  );

  test('AI catalog delivers every trainable execution rhythm', () {
    final ai = catalog.toAiCatalog();
    final rhythms = engine.rhythmsFromCatalog(ai);
    final trainable = catalog.allActions.where((a) => a.availableForTraining);
    for (final action in trainable) {
      final execution =
          (action.raw['rhythm']! as Map<String, Object?>)['execution']!
              as Map<String, Object?>;
      // Only the training pace travels; media fps/frames never do.
      expect(ai[action.id]!.raw['rhythm'], execution, reason: action.id);
      expect(action.executionRhythm, execution, reason: action.id);
      final rhythm = rhythms[action.id]!;
      expect(rhythm.source, engine.RhythmSource.catalog, reason: action.id);
      final expected = engine.Rhythm.fromJson(
        Map<String, dynamic>.from(execution),
      );
      expect(rhythm.toJson(), expected.toJson(), reason: action.id);
      final isPair = execution['repUnit'] == 'left+right';
      expect(rhythm.alternatePair, isPair, reason: action.id);
      if (isPair) {
        expect(rhythm.pairFirstSide, execution['startingSide'] ?? 'right');
      }
    }
  });

  testWidgets('single practice follows the bundled catalog for every action', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(SizedBox).last);
    final rhythms = engine.rhythmsFromCatalog(catalog.toAiCatalog());
    final sessions = engine.SessionBuilder(rhythms: rhythms, prepSeconds: 0);
    for (final action in catalog.semanticCompleteActions) {
      final player =
          PoseHubSinglePracticePage(
                action: action,
                mediaBaseUri: Uri.parse('file:///pack/'),
              ).build(context)
              as TrainerPlayer;
      final item = player.plan.blocks.single.items.single;
      final actual = engine.SessionBuilder(
        rhythms: player.rhythms,
        prepSeconds: player.prepSeconds,
      );
      expect(
        actual.rhythmOf(item).toJson(),
        sessions.rhythmOf(item).toJson(),
        reason: action.id,
      );
      final seconds = sessions
          .phases(player.plan)
          .fold<double>(0, (sum, phase) => sum + phase.seconds);
      expect(
        player.plan.targetMinutes,
        (seconds / 60).ceil(),
        reason: action.id,
      );
    }
  });

  testWidgets('practice respects pack pace precedence and legacy fallbacks', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(SizedBox).last);
    final source = _futureRelease();
    final actions = (source['actions']! as List)
        .cast<Map<String, dynamic>>()
        .where((a) => (a['defaultDose'] as Map?)?['mode'] == 'reps')
        .take(6)
        .toList();
    for (final action in actions) {
      (action['rhythm'] as Map).remove('execution');
      action['training'] = {'kind': 'rep_cycle', 'phases': 'go=4.5s'};
    }
    void execution(int index, Object? value) {
      (actions[index]['rhythm'] as Map)['execution'] = value;
    }

    execution(0, {'kind': 'rep_hold', 'phases': 'go=1s; hold=2s; back=1s'});
    execution(1, null); // Declared unknown pace means manual reps.
    execution(2, {'kind': 'rep_cycle', 'phases': 'go=0s'});
    execution(3, {'kind': 'rep_cycle', 'phases': 'invalid'});
    actions[4].remove('training');
    (actions[4]['defaultDose'] as Map)['holdSeconds'] = 6;
    final pack = PoseHubAppTestCatalog.fromJson(source);
    engine.Rhythm pace(int index) {
      final action = pack.tryGet(actions[index]['id'] as String)!;
      final player =
          PoseHubSinglePracticePage(
                action: action,
                mediaBaseUri: Uri.parse('file:///pack/'),
                startMode: TrainerStartMode.preview,
              ).build(context)
              as TrainerPlayer;
      return player.rhythms[action.id]!;
    }

    expect(pace(0).cycleFor(), 4);
    expect(pace(1).selfPaced, isTrue);
    expect(pace(2).cycleFor(), 4.5);
    expect(pace(3).cycleFor(), 4.5);
    expect(pace(4).cycleFor(), 6);
    expect(pace(5).cycleFor(), 4.5);
  });

  testWidgets('practice estimate includes guided sets and custom switch gap', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(SizedBox).last);
    final action = catalog.tryGet('n-slider-lateral')!;
    final voice = TrainerVoice(
      source: _PracticeGuideSource(action),
      output: TrainerVoice.silent.output,
      scriptBuilder: (source, lang) =>
          engine.SessionScript(source: source, lang: lang, switchSeconds: 10),
    );
    final player =
        PoseHubSinglePracticePage(
              action: action,
              mediaBaseUri: Uri.parse('file:///pack/'),
              voice: voice,
            ).build(context)
            as TrainerPlayer;
    // Two sets per side: 112 s of work + 2 x 30 s rests + 10 s switch.
    expect(player.plan.targetMinutes, 4);
  });

  test('media rhythm is not delivered as a pace', () {
    final source =
        jsonDecode(File('${_bundledRoot}catalog.json').readAsStringSync())
            as Map<String, Object?>;
    final first = (source['actions']! as List).first as Map<String, Object?>;
    final rhythm = Map<String, Object?>.from(first['rhythm']! as Map)
      ..remove('execution');
    first['rhythm'] = rhythm;
    final loaded = PoseHubAppTestCatalog.fromJson(source);
    final id = first['id']! as String;
    expect(loaded.tryGet(id)!.executionRhythm, isNull);
    expect(loaded.toAiCatalog()[id]!.raw.containsKey('rhythm'), isFalse);
    final paced = engine.rhythmsFromCatalog(loaded.toAiCatalog())[id]!;
    expect(paced.source, isNot(engine.RhythmSource.catalog));
  });

  test('malformed source JSON is rejected', () async {
    await expectLater(
      PoseHubActionLibrary.load(bundle: _PackBundle(corrupt: true)),
      throwsFormatException,
    );
  });

  test(
    'loader accepts a self-consistent future version without a hash pin',
    () async {
      final future = _futureRelease();
      final loaded = await PoseHubActionLibrary.load(
        bundle: _PackBundle(catalogBytes: utf8.encode(jsonEncode(future))),
      );
      final ids = catalog.allActions.map((action) => action.id);
      expect(loaded.allActions.map((action) => action.id), orderedEquals(ids));
      expect(
        loaded.semanticCompleteActions,
        hasLength(catalog.semanticCompleteActions.length),
      );
      expect(
        loaded.pendingActions.map((a) => a.id),
        orderedEquals(catalog.pendingActions.map((a) => a.id)),
      );
      expect(loaded.toAiCatalog().length, catalog.toAiCatalog().length);
      expect(
        (loaded.raw['mediaDistribution']! as Map<String, Object?>)['version'],
        'app-pack-r2-v999',
      );
    },
  );

  test('loader rejects inconsistent future media manifests', () async {
    final future = _futureRelease();
    final distribution = future['mediaDistribution']! as Map<String, Object?>;
    distribution['mediaFiles'] = (distribution['mediaFiles']! as int) + 1;
    await expectLater(
      PoseHubActionLibrary.load(
        bundle: _PackBundle(catalogBytes: utf8.encode(jsonEncode(future))),
      ),
      throwsFormatException,
    );
  });

  test(
    'loader follows the canonical path declared by a future catalogue',
    () async {
      final future = _futureRelease();
      const path = 'catalog/revisions/v4.json';
      (future['semanticCatalog']! as Map<String, Object?>)['path'] = path;
      final canonicalBytes = await File(
        '${_bundledRoot}catalog/catalog.json',
      ).readAsBytes();
      final loaded = await PoseHubActionLibrary.load(
        bundle: _PackBundle(
          catalogBytes: utf8.encode(jsonEncode(future)),
          extraFiles: {
            '${PoseHubActionLibrary.assetRoot}$path': canonicalBytes,
          },
        ),
      );
      expect(loaded.semanticCatalogFile.path, path);
      expect(loaded.toAiCatalog().length, catalog.toAiCatalog().length);
    },
  );

  testWidgets(
    'browser shows two columns, hides internals, searches names and opens trainer',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: PoseHubActionBrowser(
            catalog: catalog,
            mediaBaseUri: Uri.parse('file:///pack/'),
          ),
        ),
      );
      expect(find.text('动作库'), findsOneWidget);
      expect(find.textContaining('${catalog.allActions.length}'), findsNothing);
      expect(find.textContaining('说明完整'), findsNothing);
      final grid = tester.widget<GridView>(find.byType(GridView));
      expect(
        (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        2,
      );
      expect(
        grid.childrenDelegate.estimatedChildCount,
        catalog.semanticCompleteActions.length,
      );
      final action = catalog.semanticCompleteActions.first;
      await tester.enterText(
        find.byKey(const ValueKey('posehub-search')),
        action.id,
      );
      await tester.pump();
      expect(
        find.byKey(ValueKey('posehub-action-${action.id}')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('posehub-search')),
        action.nameZh,
      );
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('posehub-action-${action.id}')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(TrainerPlayer), findsOneWidget);
      final player = tester.widget<TrainerPlayer>(find.byType(TrainerPlayer));
      expect(player.startMode, TrainerStartMode.preview);
      expect(player.prepSeconds, 10);
      expect(
        player.drillOf(action.id)!.cues,
        (action.raw['cues'] as Map)['zh'],
      );
      expect(player.drillOf(action.id)!.cue, isNull);
      expect(find.textContaining('原始'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  test('facets combine real equipment, body parts and training type', () {
    final actions = catalog.semanticCompleteActions;
    final filtered = actions
        .where(
          (a) => PoseHubActionFacets.matches(
            a,
            equipment: 'mat',
            bodyPart: '核心',
            type: '力量',
          ),
        )
        .toList();
    expect(filtered, isNotEmpty);
    expect(
      filtered.every((a) => (a.raw['equipment'] as List).contains('mat')),
      isTrue,
    );
    expect(
      filtered.every(
        (a) => const ['core', 'strength'].contains(a.raw['category']),
      ),
      isTrue,
    );
    expect(catalog.pendingActions.any(PoseHubActionFacets.matches), isFalse);
    expect(
      actions.where((a) => PoseHubActionFacets.matches(a, equipment: '徒手')),
      everyElement(
        predicate<PoseHubPackAction>(
          (a) => (a.raw['equipment'] as List).isEmpty,
        ),
      ),
    );
    expect(
      actions
          .expand(PoseHubActionFacets.equipment)
          .toSet()
          .difference(poseHubEquipmentLabels.keys.toSet()),
      isEmpty,
    );
  });

  testWidgets(
    'single practice retains training default and forwards preview events',
    (tester) async {
      final action = catalog.semanticCompleteActions.first;
      TrainerPlayer? player;
      void started() {}
      Future<void> completed(SessionResult result) async {}
      for (final preview in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                final page = preview
                    ? PoseHubSinglePracticePage(
                        action: action,
                        mediaBaseUri: Uri.parse('file:///pack/'),
                        startMode: TrainerStartMode.preview,
                        onStartTraining: started,
                        onCompleted: completed,
                      )
                    : PoseHubSinglePracticePage(
                        action: action,
                        mediaBaseUri: Uri.parse('file:///pack/'),
                      );
                player = page.build(context) as TrainerPlayer;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(
          player!.startMode,
          preview ? TrainerStartMode.preview : TrainerStartMode.training,
        );
        expect(player!.prepSeconds, preview ? 10 : 0);
        expect(player!.onStartTraining, preview ? same(started) : isNull);
        expect(player!.onCompleted, preview ? same(completed) : isNull);
        final drill = player!.drillOf(action.id)!;
        expect(drill.cues, (action.raw['cues'] as Map)['zh']);
        expect(drill.targetMuscles, action.raw['muscleGroupsZh']);
        expect(drill.equipment, '瑜伽垫');
        expect(drill.thumbnailAsset, endsWith('/${action.id}.webp'));
      }
    },
  );

  testWidgets('two-column browser supports a 320px screen and large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: PoseHubActionBrowser(
          catalog: catalog,
          mediaBaseUri: Uri.parse('file:///pack/'),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final first = catalog.semanticCompleteActions.first;
    final second = catalog.semanticCompleteActions[1];
    expect(
      tester.getTopLeft(find.byKey(ValueKey('posehub-action-${first.id}'))).dy,
      tester.getTopLeft(find.byKey(ValueKey('posehub-action-${second.id}'))).dy,
    );
    expect(
      tester.getSize(find.text(first.nameZh)).height,
      lessThanOrEqualTo(100),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
