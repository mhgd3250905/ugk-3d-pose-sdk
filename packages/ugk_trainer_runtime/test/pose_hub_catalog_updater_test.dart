import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_coach/ugk_coach.dart' as coach;
import 'package:ugk_trainer_runtime/ugk_trainer_runtime.dart';

import 'fixtures/themed_pose_hub_catalog.dart';

const _assetDir = 'test/fixtures/pose_hub/r2-v1/';
final _bundledDir = PoseHubActionLibrary.assetRoot.replaceFirst(
  'packages/ugk_trainer/',
  '../ugk_trainer/',
);

/// Serves the real r2-v1 catalogue (test fixture) as a host's bundled
/// baseline: the updater logic below is pack-agnostic.
class _PackBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    final path = key.replaceFirst(PoseHubActionLibrary.assetRoot, _assetDir);
    return ByteData.sublistView(await File(path).readAsBytes());
  }
}

/// No network: every response is scripted per URL.
class _FakeHttp implements PoseHubCatalogHttpClient {
  final routes =
      <String, PoseHubCatalogHttpResponse Function(Map<String, String>)>{};
  final requests = <String>[];
  final requestHeaders = <Map<String, String>>[];

  void serve(String url, List<int> body, {String? etag}) => routes[url] =
      (headers) => etag != null && headers['If-None-Match'] == etag
      ? PoseHubCatalogHttpResponse(304, Uint8List(0), etag: etag)
      : PoseHubCatalogHttpResponse(200, Uint8List.fromList(body), etag: etag);

  @override
  Future<PoseHubCatalogHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int maxBytes = 64 * 1024 * 1024,
  }) async {
    requests.add(uri.toString());
    requestHeaders.add(headers);
    final route = routes[uri.toString()];
    if (route == null) throw const SocketException('offline');
    final response = route(headers);
    if (response.body.length > maxBytes) {
      throw const HttpException('Response exceeds its size limit');
    }
    return response;
  }
}

const _pointerUrl = 'https://media.uuugk.win/pack/channels/dev.json';
const _config = PoseHubCatalogUpdateConfig(channel: PoseHubCatalogChannel.dev);

Map<String, Object?> _pointer(
  String pack,
  List<int> catalog, {
  String? sha,
  int? bytes,
  String minSdk = '0.7.0',
}) => {
  'schema': 1,
  'pack': pack,
  'catalog': 'https://media.uuugk.win/pack/$pack/catalog.json',
  'catalog_sha256': sha ?? sha256.convert(catalog).toString(),
  'catalog_bytes': bytes ?? catalog.length,
  'min_sdk': minSdk,
  'published_at': '2026-11-04T17:47:00+08:00',
};

List<int> _json(Object value) => utf8.encode(jsonEncode(value));

/// A small catalogue with only [count] fixture actions (missing all R1 IDs).
List<int> _smallCatalog(String pack, int count) {
  const flags = {
    'status': 'test-unreviewed',
    'reviewed': false,
    'releaseEligible': false,
  };
  final rows = [
    for (var i = 0; i < count; i++)
      {
        'id': 'action-$i',
        'nameZh': 'Fixture $i',
        ...flags,
        'availableForApp': true,
        'availableForTraining': false,
        'trainingDefinitionComplete': false,
        'trainingSemantics': {
          ...flags,
          'status': 'partial-fixture',
          'definitionComplete': false,
          'missingRequiredFields': ['defaultDose'],
          'unknownFields': [],
          'videoLoopIsTrainingDose': false,
        },
        'rhythm': {'videoLoopIsTrainingDose': false},
        'files': {
          for (final role in ['video', 'cover', 'thumbnail'])
            role: {
              'path':
                  'media/action-$i/$role.${role == 'video' ? 'mp4' : 'webp'}',
              'bytes': 4,
              'sha256': sha256.convert([i, 1, 2, role.length]).toString(),
            },
        },
      },
  ];
  return _json({
    'format': 'pose-hub-app-test-catalog@1',
    'id': 'fixture',
    'pack': pack,
    ...flags,
    'totalCount': count,
    'readyCount': count,
    'pendingCount': 0,
    'actions': rows,
    'semanticCatalog': {
      'path': 'catalog/catalog.json',
      'bytes': 2,
      'sha256': sha256.convert(utf8.encode('{}')).toString(),
      'version': '0.0.0',
    },
    'trainingSemantics': {
      ...flags,
      'definitionCompleteCount': 0,
      'definitionCompleteIds': [],
      'incompleteActionIds': [for (final r in rows) r['id']],
      'videoLoopIsTrainingDose': false,
    },
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List r1Bytes;
  late Uint8List semanticBytes;
  late coach.PoseHubAppTestCatalog bundled;

  /// The real R1 catalogue re-released as [pack] (same IDs, add-only OK).
  List<int> repack(String pack) {
    final raw = jsonDecode(utf8.decode(r1Bytes)) as Map<String, Object?>;
    return _json({...raw, 'pack': pack});
  }

  late _FakeHttp http;
  late MemoryPoseHubCatalogStore store;
  late List<PoseHubCatalogUpdateEvent> events;
  late DateTime now;

  PoseHubCatalogUpdater updater() => PoseHubCatalogUpdater(
    config: _config,
    store: store,
    http: http,
    now: () => now,
    loadLocal: () async => await readVerifiedPoseHubCatalog(store) ?? bundled,
    onEvent: events.add,
  );

  void publish(
    String pack,
    List<int> catalog, {
    Map<String, Object?>? pointer,
    String? etag,
  }) {
    http.serve(
      _pointerUrl,
      _json(pointer ?? _pointer(pack, catalog)),
      etag: etag,
    );
    http.serve('https://media.uuugk.win/pack/$pack/catalog.json', catalog);
    http.serve(
      'https://media.uuugk.win/pack/$pack/catalog/catalog.json',
      semanticBytes,
    );
  }

  Future<String> loadedPack() async => poseHubPackVersionOf(
    await PoseHubActionLibrary.load(
      bundle: _PackBundle(),
      verifiedCache: store,
    ),
  );

  test(
    'updated catalogue keeps themed descriptors without fetching media',
    () async {
      const pack = 'r2-v23';
      final raw = jsonDecode(utf8.decode(r1Bytes)) as Map<String, Object?>;
      final id = bundled.allActions.first.id;
      final next = _json(addFixtureThemes({...raw, 'pack': pack}, id));
      publish(pack, next, pointer: _pointer(pack, next, minSdk: '0.9.0'));

      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      final updated = await readVerifiedPoseHubCatalog(store);
      final action = updated!.tryGet(id)!;
      expect(action.mediaFor(coach.PoseHubMediaTheme.light).skin, 'tech-white');
      expect(action.mediaFor(coach.PoseHubMediaTheme.dark).skin, 'neon-night');
      expect(http.requests, everyElement(endsWith('.json')));
    },
  );

  setUpAll(() async {
    r1Bytes = await File('${_assetDir}catalog.json').readAsBytes();
    semanticBytes = await File(
      '${_assetDir}catalog/catalog.json',
    ).readAsBytes();
    bundled = await PoseHubActionLibrary.loadBundled(bundle: _PackBundle());
  });

  setUp(() {
    http = _FakeHttp();
    store = MemoryPoseHubCatalogStore();
    events = [];
    now = DateTime.utc(2026, 11, 4, 10);
  });

  test(
    'activation completion waits for the app and reports parsed data',
    () async {
      const pack = 'r2-v44';
      publish(pack, repack(pack));
      final appEntered = Completer<coach.PoseHubAppTestCatalog>();
      final appReady = Completer<void>();
      final outcomes = <PoseHubCatalogUpdateOutcome>[];
      final controller = PoseHubCatalogUpdateController(
        updater: updater(),
        activateCatalog: (catalog) {
          appEntered.complete(catalog);
          return appReady.future;
        },
        onOutcome: outcomes.add,
      );
      final progress = <PoseHubDisplayUpdateProgress>[];
      final activations = <PoseHubCatalogActivation>[];
      final progressSub = controller.displayProgress.listen(progress.add);
      final activationSub = controller.activations.listen(activations.add);
      addTearDown(controller.dispose);
      addTearDown(progressSub.cancel);
      addTearDown(activationSub.cancel);

      final check = controller.maybeCheck();
      final candidate = await appEntered.future;
      expect(poseHubPackVersionOf(candidate), pack);
      expect(progress.single.phase, PoseHubDisplayUpdatePhase.downloading);
      expect(activations, isEmpty);
      expect(outcomes, isEmpty);

      final completed = controller.displayProgress.firstWhere(
        (event) => event.phase == PoseHubDisplayUpdatePhase.completed,
      );
      final activated = controller.activations.first;
      appReady.complete();
      expect(await check, PoseHubCatalogUpdateOutcome.updated);
      expect((await completed).version, pack);
      final result = await activated;
      expect(result.catalog, same(candidate));
      expect(result.version, pack);
      expect(result.count, bundled.allActions.length);
      expect(outcomes, [PoseHubCatalogUpdateOutcome.updated]);
    },
  );

  test(
    'an app activation failure retries the verified catalogue offline',
    () async {
      const pack = 'r2-v44';
      publish(pack, repack(pack));
      final attempts = <coach.PoseHubAppTestCatalog>[];
      final controller = PoseHubCatalogUpdateController(
        updater: updater(),
        activateCatalog: (catalog) async {
          attempts.add(catalog);
          if (attempts.length == 1) throw StateError('app is busy');
        },
      );
      final progress = <PoseHubDisplayUpdateProgress>[];
      final results = <PoseHubCatalogActivation>[];
      final progressSub = controller.displayProgress.listen(progress.add);
      final resultSub = controller.activations.listen(results.add);
      addTearDown(controller.dispose);
      addTearDown(progressSub.cancel);
      addTearDown(resultSub.cancel);

      final failed = controller.displayProgress.firstWhere(
        (event) => event.phase == PoseHubDisplayUpdatePhase.failed,
      );
      expect(await controller.maybeCheck(), PoseHubCatalogUpdateOutcome.failed);
      expect((await failed).version, pack);
      expect(results, isEmpty);
      expect(
        await controller.maybeCheck(),
        PoseHubCatalogUpdateOutcome.throttled,
      );
      expect(attempts, hasLength(1));

      http.routes.clear();
      http.requests.clear();
      final activated = controller.activations.first;
      expect(await controller.checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(http.requests, isEmpty);
      expect(attempts.last, same(attempts.first));
      expect((await activated).version, pack);
    },
  );

  test(
    'a cold start reuses the active cache without an update prompt',
    () async {
      const pack = 'r2-v44';
      publish(pack, repack(pack));
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(await loadedPack(), pack);
      http.requests.clear();
      final controller = PoseHubCatalogUpdateController(
        updater: updater(),
        activateCatalog: (_) async => fail('the cache is already active'),
      );
      final progress = <PoseHubDisplayUpdateProgress>[];
      final results = <PoseHubCatalogActivation>[];
      final progressSub = controller.displayProgress.listen(progress.add);
      final resultSub = controller.activations.listen(results.add);
      addTearDown(controller.dispose);
      addTearDown(progressSub.cancel);
      addTearDown(resultSub.cancel);

      expect(
        await controller.maybeCheck(),
        PoseHubCatalogUpdateOutcome.unchanged,
      );
      expect(http.requests, [_pointerUrl]);
      expect(progress, isEmpty);
      expect(results, isEmpty);
    },
  );

  testWidgets('the default themed dialog retries a failed check', (
    tester,
  ) async {
    const pack = 'r2-v44';
    final controller = PoseHubCatalogUpdateController(
      updater: updater(),
      activateCatalog: (_) async {},
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: PoseHubCatalogUpdatePresenter(
          controller: controller,
          theme: TrainerTheme.dark,
          languageTag: 'zh-CN',
          child: const Scaffold(body: Text('Library')),
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('动作库更新未生效，仍可使用当前目录。'), findsOneWidget);
    final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
    expect(dialog.backgroundColor, TrainerTheme.dark.surface);

    publish(pack, repack(pack));
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('已更新到 r2-v44，共 249 个动作'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(PoseHubCatalogUpdateDialog), findsNothing);
  });

  test(
    'the SDK bundle metadata and asset digests match its catalogue',
    () async {
      final bytes = await File('${_bundledDir}catalog.json').readAsBytes();
      expect(
        sha256.convert(bytes).toString(),
        PoseHubActionLibrary.catalogSha256,
      );
      final real = coach.PoseHubAppTestCatalog.fromBytes(
        bytes,
        semanticCatalogBytes: await File(
          '${_bundledDir}catalog/catalog.json',
        ).readAsBytes(),
      );
      expect(poseHubPackVersionOf(real), PoseHubActionLibrary.packVersion);
      expect(
        PoseHubActionLibrary.mediaBaseUriFor(real).toString(),
        PoseHubActionLibrary.mediaReleaseBaseUri,
      );
      expect({
        for (final a in real.allActions) a.id,
      }, containsAll(bundled.allActions.map((action) => action.id)));
    },
  );

  test('r2-v1 fixture declares pack r2-v1, schema 1 and its media root', () {
    expect(bundled.raw['pack'], 'r2-v1');
    expect(bundled.raw['schema'], 1);
    expect(poseHubPackVersionOf(bundled), 'r2-v1');
    expect(
      sha256.convert(r1Bytes).toString(),
      '02721e4c24a0445f2a05ef185b2569dc105566d630c5b8f901da059c0945117b',
    );
    expect(bundled.allActions, hasLength(249));
    expect(bundled.raw['readyCount'], 249);
    expect(
      bundled.allActions.every(
        (a) => a.status == coach.PoseHubActionStatus.active,
      ),
      isTrue,
    );
    expect(
      PoseHubActionLibrary.mediaBaseUriFor(bundled).toString(),
      PoseHubActionLibrary.mediaReleaseBaseUri,
    );
    expect(
      TrainingMediaPolicy.publicBaseUrl,
      PoseHubActionLibrary.mediaReleaseBaseUri,
    );
    expect(_config.pointerUri.toString(), _pointerUrl);
  });

  test(
    'the generated channel pointer and r2-v1 catalogue are accepted',
    () async {
      final pointer = await File(
        'test/fixtures/pose_hub/channels/dev.json',
      ).readAsBytes();
      final parsed = PoseHubCatalogPointer.fromBytes(pointer);
      expect(parsed.pack, 'r2-v1');
      expect(parsed.minSdk, '0.8.0');
      expect(parsed.catalogBytes, r1Bytes.length);
      expect(parsed.catalogSha256, sha256.convert(r1Bytes).toString());
      http.serve(_pointerUrl, pointer);
      http.serve('https://media.uuugk.win/pack/r2-v1/catalog.json', r1Bytes);
      http.serve(
        'https://media.uuugk.win/pack/r2-v1/catalog/catalog.json',
        semanticBytes,
      );
      // A host still on a pre-pack catalogue switches to r2-v1.
      final legacy = jsonDecode(utf8.decode(r1Bytes)) as Map<String, Object?>
        ..remove('pack');
      final u = PoseHubCatalogUpdater(
        config: _config,
        store: store,
        http: http,
        now: () => now,
        loadLocal: () async => coach.PoseHubAppTestCatalog.fromJson(legacy),
        onEvent: events.add,
      );
      expect(await u.checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(await loadedPack(), 'r2-v1');
      // With r2-v1 bundled, the same pointer is a no-op.
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.unchanged);
    },
  );

  test(
    'display update reports the exact work, retries offline, and publishes verified artwork immediately',
    () async {
      const before = 'r2-v16';
      const after = 'r2-v18';
      final support = await Directory.systemTemp.createTemp('pose-hub-assets-');
      addTearDown(() => support.delete(recursive: true));
      final durable = createPoseHubCatalogFileStore('${support.path}/catalog');
      final tiny =
          jsonDecode(utf8.decode(_smallCatalog(before, 1)))
              as Map<String, Object?>;
      final released = jsonDecode(utf8.decode(r1Bytes)) as Map<String, Object?>;
      tiny['semanticCatalog'] = released['semanticCatalog'];

      Map<String, Object?> descriptor(String path, List<int> bytes) => {
        'path': path,
        'bytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      };

      final action =
          (tiny['actions'] as List<Object?>).first! as Map<String, Object?>;
      final files = action['files']! as Map<String, Object?>;
      const thumbPath = 'media/action-0/thumb.webp';
      const homePath = 'standing/home-preview.webp';
      const standingPath = 'media/action-0/standing.webp';
      const coverPath = 'media/action-0/$after/cover.webp';
      final cover = [9, 11, 22, 20];
      final thumb = [10, 11, 20];
      final standing = [10, 21, 20];
      final home = [7, 18, 29, 50, 39];
      files['thumbnail'] = descriptor(thumbPath, thumb);
      action['voice'] = {
        'files': [
          {
            ...descriptor('voice/action-0/name.m4a', [12, 0, 30]),
            'language': 'zh',
            'clipId': 'name',
          },
        ],
      };
      final baseline = _json(tiny);
      final baselineSha = sha256.convert(baseline).toString();
      await durable.writeAtomic('packs/$before/catalog.json', baseline);
      await durable.writeAtomic('packs/$before/semantic.json', semanticBytes);
      await durable.writeAtomic(
        'current.json',
        _json({
          'pack': before,
          'catalog_sha256': baselineSha,
          'catalog_bytes': baseline.length,
        }),
      );
      final legacyThumb = File(
        '${support.path}/posehub-media/$before/$baselineSha/$thumbPath',
      );
      await legacyThumb.parent.create(recursive: true);
      await legacyThumb.writeAsBytes(thumb);
      tiny['pack'] = after;
      tiny['displayAssets'] = {'home-preview': descriptor(homePath, home)};
      files['cover'] = descriptor(coverPath, cover);
      files['standing'] = descriptor(standingPath, standing);
      final nextBytes = _json(tiny);
      publish(after, nextBytes);
      const base = 'https://media.uuugk.win/pack/$after/';
      http.serve('$base$coverPath', cover);
      http.serve('$base$homePath', home);
      // No standing image route simulates a lost connection after discovery.

      PoseHubCatalogUpdater persistentUpdater() =>
          PoseHubCatalogUpdater.withPersistentAssets(
            config: _config,
            store: durable,
            http: http,
            loadLocal: () async =>
                coach.PoseHubAppTestCatalog.fromBytes(baseline),
            assetRootDirectory: support.path,
          );
      final updater = persistentUpdater();
      final progress = <PoseHubDisplayUpdateProgress>[];
      final activated = <coach.PoseHubAppTestCatalog>[];
      final progressSub = updater.displayProgress.listen(progress.add);
      final catalogSub = updater.catalogChanges.listen(activated.add);
      addTearDown(progressSub.cancel);
      addTearDown(catalogSub.cancel);

      expect(await updater.maybeCheck(), PoseHubCatalogUpdateOutcome.failed);
      expect(
        poseHubPackVersionOf((await readVerifiedPoseHubCatalog(durable))!),
        before,
      );
      expect(activated, isEmpty);
      expect(progress.first.phase, PoseHubDisplayUpdatePhase.downloading);
      expect(progress.first.totalsKnown, isFalse);
      final planned = progress.firstWhere((event) => event.totalsKnown);
      expect(planned.totalFiles, 4);
      expect(
        planned.totalBytes,
        nextBytes.length + cover.length + home.length + standing.length,
      );
      expect(progress.last.phase, PoseHubDisplayUpdatePhase.failed);
      expect(
        http.requests,
        unorderedEquals([
          _pointerUrl,
          '${base}catalog.json',
          '$base$standingPath',
          '$base$coverPath',
          '$base$homePath',
        ]),
      );

      http.serve('$base$standingPath', standing);
      http.requests.clear();
      expect(await updater.checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(progress.last.phase, PoseHubDisplayUpdatePhase.completed);
      expect(progress.last.completedFiles, progress.last.totalFiles);
      expect(progress.last.receivedBytes, progress.last.totalBytes);
      final current = activated.single;
      expect(poseHubPackVersionOf(current), after);
      expect(
        poseHubPackVersionOf((await readVerifiedPoseHubCatalog(durable))!),
        after,
      );
      expect(http.requests, [
        _pointerUrl,
        '${base}catalog.json',
        '$base$standingPath',
      ]);
      final images = PoseHubImageCache(
        rootDirectory: support.path,
        loadBytes: (_, _) async =>
            throw StateError('downloaded after publication'),
      );
      expect(current.displayAssets['home-preview']?.path, homePath);
      expect(
        current.displayMediaFiles.map((file) => file.path),
        unorderedEquals([homePath, coverPath, thumbPath, standingPath]),
      );
      for (final file in current.displayMediaFiles) {
        final uri = await images.ensureFile(
          file,
          mediaBaseUri: Uri.parse(base),
        );
        expect(
          sha256.convert(await File.fromUri(uri).readAsBytes()).toString(),
          file.sha256,
        );
      }

      progress.clear();
      http.requests.clear();
      final restarted = persistentUpdater();
      final restartSubscription = restarted.displayProgress.listen(
        progress.add,
      );
      addTearDown(restartSubscription.cancel);
      expect(
        await restarted.maybeCheck(),
        PoseHubCatalogUpdateOutcome.unchanged,
      );
      expect(http.requests, [_pointerUrl]);
      expect(progress, isEmpty);
    },
  );

  test('pointer parsing rejects bad fields', () {
    final good = _pointer('r2-v2', [1, 2, 3]);
    final parsed = PoseHubCatalogPointer.fromJson(good);
    expect(parsed.pack, 'r2-v2');
    expect(parsed.catalogBytes, 3);
    for (final bad in [
      {...good, 'schema': 2},
      {...good, 'pack': 'R2 v1'},
      {...good, 'catalog': 'http://media.uuugk.win/x.json'},
      {...good, 'catalog_sha256': 'abc'},
      {...good, 'catalog_bytes': 0},
      {...good, 'min_sdk': '1.0'},
    ]) {
      expect(() => PoseHubCatalogPointer.fromJson(bad), throwsFormatException);
    }
    expect(comparePoseHubSdkVersions('0.10.0', '0.9.9'), greaterThan(0));
  });

  test(
    'a non-ISO published_at warns and still updates the verified cache',
    () async {
      final next = repack('r2-v2');
      final pointer = _pointer('r2-v2', next)
        ..['published_at'] = 'Sat 2026-11-07 12:45 AM CST (UTC+08:00)';
      final parsed = PoseHubCatalogPointer.fromBytes(_json(pointer));
      expect(parsed.publishedAt, isNull);
      expect(parsed.publishedAtUnparsed, isTrue);
      publish('r2-v2', next, pointer: pointer);

      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(events.map((event) => event.name), [
        PoseHubCatalogUpdateEvent.publishedAtUnparsed,
        PoseHubCatalogUpdateEvent.updated,
      ]);
      expect(events.first.pack, 'r2-v2');
      expect(await loadedPack(), 'r2-v2');
      final current =
          jsonDecode(utf8.decode((await store.read('current.json'))!))
              as Map<String, Object?>;
      expect(current.containsKey('published_at'), isFalse);
    },
  );

  test('an ISO published_at updates and preserves its timestamp', () async {
    final next = repack('r2-v2');
    final pointer = _pointer('r2-v2', next)
      ..['published_at'] = '2026-11-07T00:45:00+08:00';
    final expected = DateTime.utc(2026, 11, 6, 16, 45);
    final parsed = PoseHubCatalogPointer.fromBytes(_json(pointer));
    expect(parsed.publishedAt, expected);
    expect(parsed.publishedAtUnparsed, isFalse);
    publish('r2-v2', next, pointer: pointer);

    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
    expect(events.single.name, PoseHubCatalogUpdateEvent.updated);
    final current =
        jsonDecode(utf8.decode((await store.read('current.json'))!))
            as Map<String, Object?>;
    expect(current['published_at'], expected.toIso8601String());
    expect(await loadedPack(), 'r2-v2');
  });

  test('a missing published_at updates without a warning', () async {
    final next = repack('r2-v2');
    final pointer = _pointer('r2-v2', next)..remove('published_at');
    final parsed = PoseHubCatalogPointer.fromBytes(_json(pointer));
    expect(parsed.publishedAt, isNull);
    expect(parsed.publishedAtUnparsed, isFalse);
    publish('r2-v2', next, pointer: pointer);

    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
    expect(events.single.name, PoseHubCatalogUpdateEvent.updated);
    expect(await loadedPack(), 'r2-v2');
  });

  test('offline first launch uses the bundled baseline', () async {
    expect(await updater().maybeCheck(), PoseHubCatalogUpdateOutcome.failed);
    expect(events.single.name, PoseHubCatalogUpdateEvent.failed);
    expect(events.single.reason, startsWith('pointer_download_failed'));
    expect(await loadedPack(), 'r2-v1');
    final loaded = await PoseHubActionLibrary.load(
      bundle: _PackBundle(),
      verifiedCache: store,
    );
    expect(loaded.allActions, hasLength(249));
  });

  test('unchanged pointer ends; stored ETag then gets 304', () async {
    publish('r2-v1', r1Bytes, etag: '"e1"');
    final u = updater();
    expect(await u.checkNow(), PoseHubCatalogUpdateOutcome.unchanged);
    expect(http.requests, [_pointerUrl]);
    expect(await u.checkNow(), PoseHubCatalogUpdateOutcome.notModified);
    expect(http.requestHeaders.last['If-None-Match'], '"e1"');
    expect(events, isEmpty);
  });

  test(
    'a stale ETag cannot hide a lost semantic catalogue after restart',
    () async {
      publish('r2-v2', repack('r2-v2'), etag: '"v2"');
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(
        await updater().checkNow(),
        PoseHubCatalogUpdateOutcome.notModified,
      );
      await store.delete('packs/r2-v2/semantic.json');
      expect(await loadedPack(), 'r2-v1');

      http.requestHeaders.clear();
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(http.requestHeaders.first['If-None-Match'], isNull);
      expect(await loadedPack(), 'r2-v2');
      expect(
        await updater().checkNow(),
        PoseHubCatalogUpdateOutcome.notModified,
      );
    },
  );

  test(
    'an offline check cannot preserve an ETag for a corrupt catalogue',
    () async {
      publish('r2-v2', repack('r2-v2'), etag: '"v2"');
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      store.values['packs/r2-v2/catalog.json']![0] ^= 1;
      final servePointer = http.routes.remove(_pointerUrl)!;
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.failed);
      expect(await loadedPack(), 'r2-v1');
      http.routes[_pointerUrl] = servePointer;
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(await loadedPack(), 'r2-v2');
    },
  );

  test('a legacy ETag with plan scope but no pack is refreshed once', () async {
    publish('r2-v1', r1Bytes, etag: '"e1"');
    await store.writeAtomic(
      'state.json',
      _json({
        'plan_scope': '${_config.sdkVersion}:${_config.pointerUri}',
        'etag': '"e1"',
      }),
    );
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.unchanged);
    expect(http.requestHeaders.first['If-None-Match'], isNull);
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.notModified);
  });

  test(
    'an ETag never crosses channels sharing the same catalogue store',
    () async {
      publish('r2-v1', r1Bytes, etag: '"same"');
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.unchanged);
      const beta = PoseHubCatalogUpdateConfig(
        channel: PoseHubCatalogChannel.beta,
      );
      http.serve(
        beta.pointerUri.toString(),
        _json(_pointer('r2-v1', r1Bytes)),
        etag: '"same"',
      );
      final other = PoseHubCatalogUpdater(
        config: beta,
        store: store,
        http: http,
        loadLocal: () async => bundled,
      );
      expect(await other.checkNow(), PoseHubCatalogUpdateOutcome.unchanged);
      expect(http.requestHeaders.last['If-None-Match'], isNull);
      expect(await other.checkNow(), PoseHubCatalogUpdateOutcome.notModified);
    },
  );

  test('SHA-256 mismatch keeps the old catalogue', () async {
    final next = repack('r2-v2');
    publish('r2-v2', next, pointer: _pointer('r2-v2', next, sha: 'a' * 64));
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.failed);
    expect(events.single.reason, 'catalog_sha256_mismatch');
    expect(await store.read('current.json'), isNull);
    expect(await loadedPack(), 'r2-v1');
  });

  test('byte-count mismatch is rejected', () async {
    final next = repack('r2-v2');
    publish(
      'r2-v2',
      next,
      pointer: _pointer('r2-v2', next, bytes: next.length + 10),
    );
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.failed);
    expect(events.single.reason, startsWith('catalog_bytes_mismatch'));
    expect(await loadedPack(), 'r2-v1');
  });

  test('min_sdk above this SDK blocks without downloading', () async {
    final next = repack('r2-v2');
    publish('r2-v2', next, pointer: _pointer('r2-v2', next, minSdk: '9.0.0'));
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.blocked);
    expect(events.single.name, PoseHubCatalogUpdateEvent.blocked);
    expect(events.single.pack, 'r2-v2');
    expect(http.requests, [_pointerUrl]);
    expect(await loadedPack(), 'r2-v1');
  });

  test('from r2-v2 on, a catalogue missing an action ID is rejected', () async {
    publish('r2-v2', repack('r2-v2'));
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
    events.clear();
    publish('r2-v3', _smallCatalog('r2-v3', 3));
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.failed);
    expect(events.single.reason, startsWith('missing_action_ids: '));
    expect(events.single.reason, contains(bundled.allActions.first.id));
    expect(await loadedPack(), 'r2-v2');
  });

  test(
    'a pre-pack catalogue is not a baseline for the add-only rule',
    () async {
      final legacy = jsonDecode(utf8.decode(r1Bytes)) as Map<String, Object?>
        ..remove('pack');
      publish('r2-v2', _smallCatalog('r2-v2', 3));
      final u = PoseHubCatalogUpdater(
        config: _config,
        store: store,
        http: http,
        now: () => now,
        loadLocal: () async => coach.PoseHubAppTestCatalog.fromJson(legacy),
        onEvent: events.add,
      );
      expect(await u.checkNow(), PoseHubCatalogUpdateOutcome.failed);
      // Passes the ID rule; this fixture then fails on its semantic file.
      expect(events.single.reason, startsWith('semantic_'));
    },
  );

  test('action status is three-state and defaults to active', () {
    final raw =
        jsonDecode(utf8.decode(_smallCatalog('r2-v2', 4)))
            as Map<String, Object?>;
    final actions = raw['actions']! as List<Object?>;
    (actions[1]! as Map<String, Object?>)['status'] = 'active';
    (actions[2]! as Map<String, Object?>)
      ..['status'] = 'not_recommended'
      ..['status_since'] = 'r2-v3';
    (actions[3]! as Map<String, Object?>)['status'] = 'retired';
    final catalog = coach.PoseHubAppTestCatalog.fromJson(raw);
    expect(catalog.allActions.map((a) => a.status), [
      coach.PoseHubActionStatus.active, // fixture review label
      coach.PoseHubActionStatus.active,
      coach.PoseHubActionStatus.notRecommended,
      coach.PoseHubActionStatus.retired,
    ]);
    expect(catalog.allActions[2].statusSince, 'r2-v3');
    expect(catalog.allActions[0].statusSince, isNull);
    expect(
      bundled.allActions.every(
        (a) => a.status == coach.PoseHubActionStatus.active,
      ),
      isTrue,
    );
    (actions[3]! as Map<String, Object?>)['status'] = 'deleted';
    expect(
      () => coach.PoseHubAppTestCatalog.fromJson(raw),
      throwsFormatException,
    );
  });

  test('success applies on next load; an interrupted later download keeps '
      'it', () async {
    final before = await PoseHubActionLibrary.load(
      bundle: _PackBundle(),
      verifiedCache: store,
    );
    publish('r2-v2', repack('r2-v2'));
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
    expect(events.single.name, PoseHubCatalogUpdateEvent.updated);
    expect(
      http.requests.last,
      'https://media.uuugk.win/pack/r2-v2/catalog/catalog.json',
    );
    // The catalogue already in use is untouched; the next load switches.
    expect(poseHubPackVersionOf(before), 'r2-v1');
    final next = await PoseHubActionLibrary.load(
      bundle: _PackBundle(),
      verifiedCache: store,
    );
    expect(poseHubPackVersionOf(next), 'r2-v2');
    expect(next.allActions, hasLength(249));
    // Metadata-only repack: media stays where its distribution says.
    expect(
      PoseHubActionLibrary.mediaBaseUriFor(next).toString(),
      'https://media.uuugk.win/pack/r2-v1/',
    );

    // r2-v3 is announced but its catalogue download breaks off.
    events.clear();
    final v2 = repack('r2-v3');
    http.serve(_pointerUrl, _json(_pointer('r2-v3', v2)));
    http.routes['https://media.uuugk.win/pack/r2-v3/catalog.json'] = (_) =>
        throw const SocketException('connection reset');
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.failed);
    expect(events.single.reason, startsWith('catalog_download_failed'));
    expect(await loadedPack(), 'r2-v2');
  });

  test(
    'a pointer naming an older pack than the one in use is a no-op',
    () async {
      publish('r2-v2', repack('r2-v2'));
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      events.clear();
      publish('r2-v1', r1Bytes);
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.unchanged);
      expect(events, isEmpty);
      expect(await loadedPack(), 'r2-v2');
      expect(comparePoseHubPacks('r2-v1', 'r2-v2'), lessThan(0));
      expect(comparePoseHubPacks('r2-v10', 'r2-v9'), greaterThan(0));
      expect(comparePoseHubPacks('r1-v3', 'r2-v1'), lessThan(0));
      expect(comparePoseHubPacks('beta', 'r2-v1'), isNull);
    },
  );

  test('a cached pack older than the bundled one never shadows it', () async {
    publish('r1-v9', repack('r1-v9'));
    final legacy = jsonDecode(utf8.decode(r1Bytes)) as Map<String, Object?>
      ..remove('pack');
    final u = PoseHubCatalogUpdater(
      config: _config,
      store: store,
      http: http,
      now: () => now,
      loadLocal: () async => coach.PoseHubAppTestCatalog.fromJson(legacy),
    );
    expect(await u.checkNow(), PoseHubCatalogUpdateOutcome.updated);
    expect(
      poseHubPackVersionOf((await readVerifiedPoseHubCatalog(store))!),
      'r1-v9',
    );
    expect(await loadedPack(), 'r2-v1');
  });

  test('a tampered cache falls back to the bundled baseline', () async {
    publish('r2-v2', repack('r2-v2'));
    expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
    final cached = store.values['packs/r2-v2/catalog.json']!;
    cached[cached.length - 2] ^= 1;
    expect(await loadedPack(), 'r2-v1');
  });

  test('checks on every launch, then at most once per 24 hours', () async {
    publish('r2-v1', r1Bytes);
    final launch = updater();
    expect(await launch.maybeCheck(), PoseHubCatalogUpdateOutcome.unchanged);
    now = now.add(const Duration(hours: 23));
    expect(await launch.maybeCheck(), PoseHubCatalogUpdateOutcome.throttled);
    expect(http.requests, hasLength(1));
    // A new App launch checks immediately, even within 24 hours.
    expect(await updater().maybeCheck(), PoseHubCatalogUpdateOutcome.unchanged);
    expect(http.requests, hasLength(2));
    now = now.add(const Duration(hours: 23, minutes: 59));
    expect(await launch.maybeCheck(), PoseHubCatalogUpdateOutcome.throttled);
    now = now.add(const Duration(minutes: 1));
    expect(await launch.maybeCheck(), PoseHubCatalogUpdateOutcome.unchanged);
    expect(http.requests, hasLength(3));
  });

  test(
    'after a switch only the current and previous packs stay cached',
    () async {
      for (final pack in ['r2-v2', 'r2-v3']) {
        publish(pack, repack(pack));
        expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      }
      Set<String> cachedPacks() => {
        for (final key in store.values.keys)
          if (key.startsWith('packs/')) key.split('/')[1],
      };
      expect(cachedPacks(), {'r2-v2', 'r2-v3'});
      publish('r2-v4', repack('r2-v4'));
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.updated);
      expect(cachedPacks(), {'r2-v3', 'r2-v4'});
      expect(await loadedPack(), 'r2-v4');
      // A failed update deletes nothing.
      http.serve(_pointerUrl, _json(_pointer('r2-v5', repack('r2-v5'))));
      expect(await updater().checkNow(), PoseHubCatalogUpdateOutcome.failed);
      expect(cachedPacks(), {'r2-v3', 'r2-v4'});
    },
  );

  test('the SDK compares min_sdk against 1.0.3', () {
    expect(poseHubCatalogSdkVersion, '1.0.3');
    expect(_config.sdkVersion, '1.0.3');
  });

  test('file store writes atomically and reads back', () async {
    final dir = await Directory.systemTemp.createTemp('posehub-cache-');
    addTearDown(() => dir.delete(recursive: true));
    store = MemoryPoseHubCatalogStore();
    final files = createPoseHubCatalogFileStore(dir.path);
    await files.writeAtomic('packs/r2-v2/catalog.json', [1, 2, 3]);
    expect(await files.read('packs/r2-v2/catalog.json'), [1, 2, 3]);
    expect(await files.read('missing.json'), isNull);
    expect(
      dir.listSync(recursive: true).where((e) => e.path.contains('.tmp-')),
      isEmpty,
    );
    await expectLater(files.read('../x'), throwsFormatException);
    await files.writeAtomic('packs/r2-v3/semantic.json', [4]);
    expect((await files.list('packs'))..sort(), ['r2-v2', 'r2-v3']);
    await files.delete('packs/r2-v2');
    await files.delete('packs/never-there');
    expect(await files.list('packs'), ['r2-v3']);
    expect(await files.read('packs/r2-v2/catalog.json'), isNull);
    expect(await files.list('missing'), isEmpty);
  });
}
