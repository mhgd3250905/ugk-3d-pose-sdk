import 'package:flutter_test/flutter_test.dart';
import 'package:ugk_trainer/ugk_trainer.dart';

import 'support.dart';

const _repMove = 'h-squat-guided';
const _sideRepMove = 'h-lunge-guided';
const _timeMove = 's-plank-guided';
const _sideTimeMove = 's-pigeon-guided';
const _cycle = 3.0;

class _ReadyCache extends CatalogVoiceCache {
  _ReadyCache()
    : super(
        store: MemoryPoseHubCatalogStore(),
        pathOf: (name) => '/cache/$name',
        http: _UnusedHttp(),
      );

  @override
  bool isReady(CatalogVoiceClip clip) => true;
}

class _UnusedHttp implements PoseHubCatalogHttpClient {
  @override
  Future<PoseHubCatalogHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int maxBytes = 64 * 1024 * 1024,
  }) => throw UnsupportedError('offline test');
}

/// Builds a LayeredVoiceSource mimicking a real Pose-Hub r2-v40 pack where
/// common clips (n.1..n.20, p.go, p.rest, p.again, sec.15, p.switch_left, ...)
/// live in catalog voiceCommon, paired with either an empty primary (FlareLab /
/// standalone Pose-Hub) or a local primary having p.di/u.sets/p.last_set.
LayeredVoiceSource _catalogVoice({
  required List<Map<String, Object?>> actions,
  VoiceSource? primary,
  bool commonHasOrdinalAndLastSet = false,
}) {
  const baseUrl = 'https://test.example/pack/';
  Map<String, Object?> commonFile(String key, double sec, String zh) => {
    'key': key,
    'language': 'zh',
    'path': 'voice/_common/r2-v40/zh/$key.m4a',
    'bytes': 1024,
    'sha256': 'a' * 64,
    'durationSeconds': sec,
    'text': zh,
  };
  final commonFiles = <Map<String, Object?>>[
    for (var i = 1; i <= 10; i++) commonFile('n.$i', 0.4, '$i'),
    commonFile('p.ready', 0.45, '准备'),
    commonFile('p.go', 0.45, '开始'),
    commonFile('p.last_rep', 0.75, '最后一次'),
    commonFile('p.release', 0.70, '慢慢还原'),
    commonFile('p.rest', 0.65, '休息'),
    commonFile('sec.15', 0.85, '15 秒'),
    commonFile('p.again', 0.85, '再来一组'),
    commonFile('p.nice', 0.60, '很好'),
    commonFile('p.switch_left', 0.80, '换左边'),
    commonFile('p.switch_right', 0.80, '换右边'),
    if (commonHasOrdinalAndLastSet) ...[
      commonFile('p.di', 0.35, '第'),
      commonFile('u.sets', 0.40, '组'),
      commonFile('p.last_set', 0.85, '最后一组'),
    ],
  ];
  final index = CatalogVoiceIndex.fromCatalogJson({
    'mediaDistribution': {'baseUrl': baseUrl},
    'voiceCommon': {'format': 'pose-hub-voice-common@1', 'files': commonFiles},
    'actions': actions,
  });
  return LayeredVoiceSource(
    primary: primary ?? ManifestVoiceSource.empty,
    catalog: index,
    cache: _ReadyCache(),
  );
}

VoiceSource _localPrimaryWithOrdinals() => ManifestVoiceSource(
  {
    'zh': {
      for (var i = 1; i <= 10; i++) 'n.$i': 400,
      'p.di': 350,
      'u.sets': 400,
      'p.last_set': 850,
      'p.rest': 650,
      'p.nice': 600,
      'p.again': 850,
      'p.go': 450,
      'p.ready': 450,
      'p.switch_left': 800,
      'p.switch_right': 800,
      'sec.15': 850,
    },
  },
  const {'start': 100, 'tick': 100, 'end': 100, 'finish': 100},
  const {},
  const {},
);

Map<String, Object?> _repAction(
  String id, {
  bool eachSide = false,
  List<String>? moreSets,
  List<String>? moreSetsSameSide,
}) => {
  'id': id,
  'name': {'zh': '测试计次', 'en': 'Test Rep'},
  if (eachSide)
    'training': {'sideSwitchSeconds': 10, 'perSide': 'each-side-separately'},
  'voiceGuide': {
    'format': 'pose-hub-voice-guide@1',
    'status': 'ready',
    'mode': 'reps',
    'repSeconds': _cycle,
    'phaseCues': 'first-2-reps',
    'count': {'key': 'n.{rep}', 'at': 'rep-end'},
    'afterSet': {
      'moreSets': ?moreSets,
      'moreSetsSameSide': ?moreSetsSameSide,
      if (eachSide) 'sideDone': ['p.switch_left'],
      'allDone': ['p.nice'],
    },
    if (eachSide)
      'sides': {
        'order': ['right', 'left'],
        'perSide': 'each-side-separately',
      },
  },
};

Map<String, Object?> _timeAction(String id, {bool eachSide = false}) => {
  'id': id,
  'name': {'zh': '测试计时', 'en': 'Test Hold'},
  if (eachSide)
    'training': {'sideSwitchSeconds': 10, 'perSide': 'each-side-separately'},
  'voiceGuide': {
    'format': 'pose-hub-voice-guide@1',
    'status': 'ready',
    'mode': 'hold',
    'set': [
      {'at': 0, 'key': 'p.go'},
      {'at': 12, 'key': 'n.3'},
      {'at': 13, 'key': 'n.2'},
      {'at': 14, 'key': 'n.1'},
    ],
    'afterSet': {
      'moreSets': ['p.release', 'p.rest', 'sec.15'],
      if (eachSide) 'moreSetsSameSide': ['p.release', 'p.rest', 'sec.15'],
      if (eachSide) 'sideDone': ['p.release', 'p.switch_left'],
      'allDone': ['p.release', 'p.nice'],
    },
    if (eachSide)
      'sides': {
        'order': ['right', 'left'],
        'perSide': 'each-side-separately',
      },
  },
};

/// Collects every spoken clip key fired within [start, end) at 50ms steps,
/// playing through a real [VoiceQueue] to catch preemption/cuts.
Future<({List<FiredCue> fired, List<SpokenLine> spoken})> _simulate(
  SessionRunner runner,
  VoiceSource source,
) async {
  final output = RecordingOutput();
  final queue = VoiceQueue(
    output: output,
    lib: source,
    settings: const VoiceSettings(voice: true, chimes: true, language: 'zh'),
  );
  final total = runner.engine.phases.fold<double>(0, (s, p) => s + p.seconds);
  final allFired = <FiredCue>[];
  for (var ms = 0; ms <= (total * 1000).round() + 200; ms += 50) {
    final t = ms / 1000.0;
    final cues = runner.update(t);
    for (final f in cues) {
      allFired.add(f);
      queue.submit(f.cue, t, scheduledAt: f.time);
    }
    queue.tick(t);
    await Future<void>.microtask(() {});
  }
  return (fired: allFired, spoken: queue.log);
}

List<String> _clipTail(Iterable<String> keys) => [
  for (final k in keys)
    k.contains('/') ? k.substring(k.lastIndexOf('/') + 1) : k,
];

void main() {
  test(
    '2-set guided counted reps with catalog-only voice plays rest, set prompt, and 3-2-1 before set 2 (no rest after last set)',
    () async {
      final voice = _catalogVoice(
        actions: [
          _repAction(_repMove, moreSets: const ['p.rest', 'sec.15']),
        ],
      );
      expect(voice.voiceGuide(_repMove), isNotNull);
      final builder = SessionBuilder(
        rhythms: {_repMove: Rhythm.fromRepSeconds(_cycle)},
        voiceGuideFor: voice.voiceGuide,
        prepSeconds: 6,
      );
      final phases = builder.phases(
        planOf([reps(_repMove, 3, sets: 2, rest: 15)]),
      );
      expect(phases.map((p) => (p.kind, p.set, p.seconds)).toList(), [
        (PhaseKind.prep, 1, 6.0),
        (PhaseKind.work, 1, 9.0),
        (PhaseKind.rest, 2, 15.0),
        (PhaseKind.work, 2, 9.0),
        (PhaseKind.done, 0, 0.0),
      ]);

      final runner = SessionRunner(
        SessionEngine(phases),
        SessionScript(source: voice, lang: 'zh'),
      );
      final sim = await _simulate(runner, voice);

      // Between set 1 (ends at t=15) and set 2 (starts at t=30):
      final restLines = sim.spoken
          .where((l) => l.start >= 15.0 - 0.05 && l.start < 30.0 - 0.01)
          .toList();
      final restClips = _clipTail(restLines.expand((l) => l.clips));

      // Rest announcement must play and never be cut before it finishes.
      expect(restClips, containsAllInOrder(['p.rest', 'sec.15']));
      final restOpener = restLines.firstWhere(
        (l) => _clipTail(l.clips).contains('p.rest'),
      );
      expect(restOpener.cutAt, isNull);

      // Set 2 announcement (p.again fallback when p.di/u.sets/p.last_set absent)
      // must precede 3-2-1 + Go before set 2 starts.
      expect(
        restClips,
        containsAllInOrder(['p.again', 'n.3', 'n.2', 'n.1', 'p.go']),
      );

      // Set 2 starts counting 1, 2, 3 at t=30, 33, 36, then finishes without rest.
      final set2Counts = [
        for (final l in sim.spoken.where((l) => l.start >= 30.0 - 0.01))
          ..._clipTail(l.clips),
      ];
      expect(set2Counts, containsAllInOrder(['n.1', 'n.2', 'n.3', 'p.nice']));
      expect(set2Counts, isNot(contains('p.rest')));
    },
  );

  test(
    '3-set guided counted reps with local primary ordinals announces 第2组 and 第3组/最后一组 + 3-2-1 before every set',
    () async {
      final voice = _catalogVoice(
        actions: [
          _repAction(_repMove, moreSets: const ['p.rest', 'sec.15']),
        ],
        primary: _localPrimaryWithOrdinals(),
      );
      expect(voice.voiceGuide(_repMove), isNotNull);
      final builder = SessionBuilder(
        rhythms: {_repMove: Rhythm.fromRepSeconds(_cycle)},
        voiceGuideFor: voice.voiceGuide,
        prepSeconds: 6,
      );
      final phases = builder.phases(
        planOf([reps(_repMove, 2, sets: 3, rest: 15)]),
      );
      expect(phases.where((p) => p.kind == PhaseKind.rest), hasLength(2));
      expect(phases.last.kind, PhaseKind.done);
      expect(phases[phases.length - 2].kind, PhaseKind.work);

      final runner = SessionRunner(
        SessionEngine(phases),
        SessionScript(source: voice, lang: 'zh'),
      );
      final sim = await _simulate(runner, voice);

      // Rest before set 2: t in [12, 27)
      final rest1 = _clipTail(
        sim.spoken
            .where((l) => l.start >= 12.0 - 0.05 && l.start < 27.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        rest1,
        containsAllInOrder([
          'p.rest',
          'sec.15',
          'p.di',
          'n.2',
          'u.sets',
          'n.3',
          'n.2',
          'n.1',
          'p.go',
        ]),
      );

      // Rest before set 3 (last set): t in [33, 48)
      final rest2 = _clipTail(
        sim.spoken
            .where((l) => l.start >= 33.0 - 0.05 && l.start < 48.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        rest2,
        containsAllInOrder([
          'p.rest',
          'sec.15',
          'p.di',
          'n.3',
          'u.sets',
          'p.last_set',
          'n.3',
          'n.2',
          'n.1',
          'p.go',
        ]),
      );
    },
  );

  test(
    '2-set guided counted action with empty afterSet.moreSets still speaks rest, set prompt, and 3-2-1',
    () async {
      final voice = _catalogVoice(
        actions: [
          _repAction(_repMove),
        ], // no moreSets authored (1-set move edited to 2)
        primary: _localPrimaryWithOrdinals(),
      );
      expect(voice.voiceGuide(_repMove), isNotNull);
      final builder = SessionBuilder(
        rhythms: {_repMove: Rhythm.fromRepSeconds(_cycle)},
        voiceGuideFor: voice.voiceGuide,
        prepSeconds: 6,
      );
      final phases = builder.phases(
        planOf([reps(_repMove, 2, sets: 2, rest: 15)]),
      );
      final runner = SessionRunner(
        SessionEngine(phases),
        SessionScript(source: voice, lang: 'zh'),
      );
      final sim = await _simulate(runner, voice);

      final restClips = _clipTail(
        sim.spoken
            .where((l) => l.start >= 12.0 - 0.05 && l.start < 27.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        restClips,
        containsAllInOrder([
          'p.rest',
          'p.di',
          'n.2',
          'u.sets',
          'n.3',
          'n.2',
          'n.1',
          'p.go',
        ]),
      );
    },
  );

  test(
    'unilateral each-side-separately 2-set counted reps plays rest, 第2组, switch-side, and 3-2-1 before every set and side',
    () async {
      final voice = _catalogVoice(
        actions: [
          _repAction(
            _sideRepMove,
            eachSide: true,
            moreSetsSameSide: const ['p.rest', 'sec.15'],
          ),
        ],
        primary: _localPrimaryWithOrdinals(),
      );
      expect(voice.voiceGuide(_sideRepMove)?.sides?.eachSideSeparately, isTrue);
      final builder = SessionBuilder(
        rhythms: {_sideRepMove: Rhythm.fromRepSeconds(_cycle)},
        voiceGuideFor: voice.voiceGuide,
        guideSideSwitchSecondsFor: voice.sideSwitchSecondsFor,
        prepSeconds: 6,
      );
      final phases = builder.phases(
        planOf([reps(_sideRepMove, 2, sets: 2, perSide: true, rest: 15)]),
      );
      expect(phases.map((p) => (p.kind, p.side, p.set)).toList(), [
        (PhaseKind.prep, null, 1),
        (PhaseKind.work, Side.right, 1),
        (PhaseKind.rest, Side.right, 2),
        (PhaseKind.work, Side.right, 2),
        (PhaseKind.switchSide, Side.left, 1),
        (PhaseKind.work, Side.left, 1),
        (PhaseKind.rest, Side.left, 2),
        (PhaseKind.work, Side.left, 2),
        (PhaseKind.done, null, 0),
      ]);

      final runner = SessionRunner(
        SessionEngine(phases),
        SessionScript(source: voice, lang: 'zh'),
      );
      final sim = await _simulate(runner, voice);

      // Right rest before set 2: [12, 27)
      final rightRest = _clipTail(
        sim.spoken
            .where((l) => l.start >= 12.0 - 0.05 && l.start < 27.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        rightRest,
        containsAllInOrder([
          'p.rest',
          'sec.15',
          'p.di',
          'n.2',
          'u.sets',
          'n.3',
          'n.2',
          'n.1',
          'p.go',
        ]),
      );

      // Switch side before left set 1: [33, 43)
      final sw = _clipTail(
        sim.spoken
            .where((l) => l.start >= 33.0 - 0.05 && l.start < 43.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        sw,
        containsAllInOrder(['p.switch_left', 'n.3', 'n.2', 'n.1', 'p.go']),
      );

      // Left rest before set 2: [49, 64)
      final leftRest = _clipTail(
        sim.spoken
            .where((l) => l.start >= 49.0 - 0.05 && l.start < 64.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        leftRest,
        containsAllInOrder([
          'p.rest',
          'sec.15',
          'p.di',
          'n.2',
          'u.sets',
          'n.3',
          'n.2',
          'n.1',
          'p.go',
        ]),
      );
    },
  );

  test(
    '2-set guided timed hold (bilateral & unilateral) plays rest, set prompt, and 3-2-1 before set 2 and second side',
    () async {
      // Bilateral timed hold with catalog-only voice
      final voice = _catalogVoice(
        actions: [
          _timeAction(_timeMove),
          _timeAction(_sideTimeMove, eachSide: true),
        ],
        commonHasOrdinalAndLastSet: true,
      );
      expect(voice.voiceGuide(_timeMove), isNotNull);
      expect(
        voice.voiceGuide(_sideTimeMove)?.sides?.eachSideSeparately,
        isTrue,
      );
      final builder = SessionBuilder(
        voiceGuideFor: voice.voiceGuide,
        guideSideSwitchSecondsFor: voice.sideSwitchSecondsFor,
        prepSeconds: 6,
      );

      // 1) Bilateral timed 2 sets
      final biPhases = builder.phases(
        planOf([timed(_timeMove, 15, sets: 2, rest: 15)]),
      );
      expect(biPhases.map((p) => (p.kind, p.set)).toList(), [
        (PhaseKind.prep, 1),
        (PhaseKind.work, 1),
        (PhaseKind.rest, 2),
        (PhaseKind.work, 2),
        (PhaseKind.done, 0),
      ]);
      final biSim = await _simulate(
        SessionRunner(
          SessionEngine(biPhases),
          SessionScript(source: voice, lang: 'zh'),
        ),
        voice,
      );
      final biRest = _clipTail(
        biSim.spoken
            .where((l) => l.start >= 21.0 - 0.05 && l.start < 36.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        biRest,
        containsAllInOrder([
          'p.rest',
          'sec.15',
          'p.di',
          'n.2',
          'u.sets',
          'n.3',
          'n.2',
          'n.1',
        ]),
      );

      // 2) Unilateral each-side-separately timed 2 sets
      final uniPhases = builder.phases(
        planOf([timed(_sideTimeMove, 15, sets: 2, perSide: true, rest: 15)]),
      );
      final uniSim = await _simulate(
        SessionRunner(
          SessionEngine(uniPhases),
          SessionScript(source: voice, lang: 'zh'),
        ),
        voice,
      );
      // Right set 1 ends at 21, right rest [21, 36), right set 2 [36, 51), switchSide [51, 61)
      final switchClips = _clipTail(
        uniSim.spoken
            .where((l) => l.start >= 51.0 - 0.05 && l.start < 61.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        switchClips,
        containsAllInOrder(['p.switch_left', 'n.3', 'n.2', 'n.1']),
      );

      // Left set 1 [61, 76), left rest [76, 91), left set 2 [91, 106), done at 106 (no rest after)
      final leftRest = _clipTail(
        uniSim.spoken
            .where((l) => l.start >= 76.0 - 0.05 && l.start < 91.0 - 0.01)
            .expand((l) => l.clips),
      );
      expect(
        leftRest,
        containsAllInOrder([
          'p.rest',
          'sec.15',
          'p.di',
          'n.2',
          'u.sets',
          'n.3',
          'n.2',
          'n.1',
        ]),
      );
      expect(uniPhases.last.kind, PhaseKind.done);
      expect(uniPhases[uniPhases.length - 2].kind, PhaseKind.work);
    },
  );
}
