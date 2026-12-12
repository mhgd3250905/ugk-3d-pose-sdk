// Extracted from SmartFit 52d30ae; shared catalogue cache behavior.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ugk_coach/ugk_coach.dart' as coach;

import 'catalog_global_video_cache_io.dart';
import 'catalog_media_content_io.dart';
import 'catalog_media_repository_types.dart';

Future<CatalogMediaFileStore> createCatalogMediaStore({
  required String revision,
  required String packVersion,
  required String? rootDirectory,
  required List<coach.PoseHubPackFile> files,
  required List<coach.PoseHubPackFile> videos,
  required List<Uri> mediaBaseUrls,
  required bool allowInsecureLocalhost,
  required Duration timeout,
  required int maxRedirects,
  required int maxVideoCacheBytes,
  required String? legacyCacheDirectory,
  required List<CatalogLegacyVideoFile> legacyVideos,
  bool contentOnly = false,
}) async {
  for (final mediaBaseUrl in mediaBaseUrls) {
    _checkUrl(mediaBaseUrl, allowInsecureLocalhost);
    if (!mediaBaseUrl.path.endsWith('/')) {
      throw const FormatException('Media base URL must be a directory.');
    }
  }
  for (final file in files) {
    _checkedPath(file.path, mayBeStanding: contentOnly);
    if (file.bytes > 128 * 1024 * 1024) {
      throw const FormatException('Media file exceeds its size limit.');
    }
  }
  final support = Directory(
    rootDirectory ?? (await getApplicationSupportDirectory()).path,
  );
  await support.create(recursive: true);
  final supportPath = await support.resolveSymbolicLinks();
  final parent = await _mediaRoot(supportPath);
  final cache = catalogGlobalVideoCache(parent);
  cache.safeFile(parent, 'content/.path-check');
  await Directory('${parent.path}/content').create();
  final root = contentOnly
      ? parent
      : Directory(
          cache
              .safeFile(parent, '$packVersion/$revision/.path-check')
              .parent
              .path,
        );
  if (!contentOnly) await root.create(recursive: true);
  final canonical = Directory(await root.resolveSymbolicLinks());
  if (!_within(canonical.path, supportPath)) {
    throw const FormatException('Media cache escaped application support.');
  }
  Directory? legacyRoot;
  if (rootDirectory == null || legacyCacheDirectory != null) {
    final cache = Directory(
      legacyCacheDirectory ?? (await getApplicationCacheDirectory()).path,
    );
    await cache.create(recursive: true);
    legacyRoot = Directory(
      '${await cache.resolveSymbolicLinks()}/training-media',
    );
  }
  final store = _FileStore(
    canonical,
    files,
    videos,
    allowInsecureLocalhost,
    timeout,
    maxRedirects,
    cache,
    catalogMediaContent(parent),
    maxVideoCacheBytes,
    legacyRoot,
    legacyVideos,
    <Directory>[Directory('$supportPath/training-media'), ?legacyRoot],
    contentOnly,
  );
  try {
    if (!contentOnly) {
      await store.initializeVideoCache('$packVersion/$revision');
    }
    return store;
  } on Object {
    store.dispose();
    rethrow;
  }
}

Future<Directory> _mediaRoot(String supportPath) async {
  final root = Directory('$supportPath/posehub-media');
  if (await FileSystemEntity.type(root.path, followLinks: false) ==
      FileSystemEntityType.link) {
    throw const FormatException('Media cache parent is a link.');
  }
  await root.create();
  return Directory(await root.resolveSymbolicLinks());
}

Future<void> pruneCatalogMediaContent({
  String? rootDirectory,
  required Set<String> keepSha256,
  Iterable<coach.PoseHubPackFile> retiredFiles = const [],
}) async {
  final support = Directory(
    rootDirectory ?? (await getApplicationSupportDirectory()).path,
  );
  if (!await support.exists()) return;
  final root = await _mediaRoot(await support.resolveSymbolicLinks());
  await catalogMediaContent(root).prune(keepSha256, retiredFiles);
}

void _checkedPath(String path, {required bool mayBeStanding}) {
  if ((!path.startsWith('media/') &&
          !(mayBeStanding && path.startsWith('standing/'))) ||
      path.length > 1024 ||
      RegExp(r'[\\:%?#\x00-\x20\x7f]').hasMatch(path) ||
      path
          .split('/')
          .any(
            (part) =>
                part.isEmpty ||
                part == '.' ||
                part == '..' ||
                part.endsWith('.'),
          )) {
    throw const FormatException('Invalid media file path.');
  }
}

bool _within(String path, String root) {
  if (Platform.isWindows) {
    path = path.toLowerCase();
    root = root.toLowerCase();
  }
  return path.startsWith('$root${Platform.pathSeparator}');
}

void _checkUrl(Uri uri, bool local, {bool redirect = false}) {
  final localHttp =
      local &&
      uri.scheme == 'http' &&
      const ['127.0.0.1', 'localhost', '::1'].contains(uri.host);
  if ((uri.scheme != 'https' && !localHttp) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (!redirect && uri.hasQuery) ||
      uri.hasFragment) {
    throw const CatalogMediaException('invalid_url', 'Media URL is invalid.');
  }
}

class _FileStore implements CatalogMediaFileStore {
  _FileStore(
    this.root,
    List<coach.PoseHubPackFile> files,
    this.videos,
    this.allowLocal,
    this.timeout,
    this.maxRedirects,
    this._videoCache,
    this._content,
    int maxVideoCacheBytes,
    this._legacyRoot,
    this._legacyVideos,
    this._legacyTrainingRoots,
    this._contentOnly,
  ) : _videoPaths = {for (final file in videos) file.path: file},
      _detachBudget = _videoCache.attach(maxVideoCacheBytes),
      _detachContent = _content.attach(files);

  final Directory root;
  final List<coach.PoseHubPackFile> videos;
  final bool allowLocal;
  final Duration timeout;
  final int maxRedirects;
  final Map<String, coach.PoseHubPackFile> _videoPaths;
  final CatalogGlobalVideoCache _videoCache;
  final CatalogMediaContent _content;
  final void Function() _detachBudget;
  final void Function() _detachContent;
  final Directory? _legacyRoot;
  final List<CatalogLegacyVideoFile> _legacyVideos;
  final List<Directory> _legacyTrainingRoots;
  final bool _contentOnly;
  final _retained = <Object, String>{};
  final _clients = <HttpClient, String>{};
  final _random = Random.secure();
  bool _disposed = false;

  @override
  Uri get mediaBaseUri => root.uri;

  void _check() {
    if (_disposed) {
      throw const CatalogMediaException(
        'disposed',
        'Media preparation stopped.',
      );
    }
  }

  Future<File> _target(String relative, {bool createParents = false}) async {
    _check();
    final parts = relative.split('/');
    var path = root.path;
    for (var i = 0; i < parts.length; i++) {
      path = '$path${Platform.pathSeparator}${parts[i]}';
      var type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.link) {
        throw const CatalogMediaException(
          'unsafe_cache',
          'Media cache path is invalid.',
        );
      }
      if (i < parts.length - 1) {
        if (type == FileSystemEntityType.notFound && createParents) {
          await Directory(path).create(recursive: true);
          type = await FileSystemEntity.type(path, followLinks: false);
        }
        if (type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.directory) {
          throw const CatalogMediaException(
            'unsafe_cache',
            'Media cache path is invalid.',
          );
        }
      }
      if (type != FileSystemEntityType.notFound) {
        final resolved = await File(path).resolveSymbolicLinks();
        if (!_within(resolved, root.path)) {
          throw const CatalogMediaException(
            'unsafe_cache',
            'Media cache path is invalid.',
          );
        }
      }
    }
    return File(path);
  }

  @override
  void Function() retainVideo(coach.PoseHubPackFile file) {
    _check();
    final known = _videoPaths[file.path];
    if (known == null ||
        known.bytes != file.bytes ||
        known.sha256 != file.sha256) {
      throw const FormatException('Unknown cache video.');
    }
    final token = Object();
    final identity = catalogVideoContentPath(file.sha256);
    _retained[token] = identity;
    _videoCache.pins.update(identity, (count) => count + 1, ifAbsent: () => 1);
    return () => _releaseVideo(token);
  }

  void _releaseVideo(Object token) {
    final path = _retained.remove(token);
    if (path == null) return;
    final count = _videoCache.pins[path]!;
    if (count == 1) {
      _videoCache.pins.remove(path);
    } else {
      _videoCache.pins[path] = count - 1;
    }
  }

  Future<void> initializeVideoCache(String namespace) => _videoCache.ordered(
    () => _videoCache.initialize(
      namespace: namespace,
      videos: videos,
      legacyRoot: _legacyRoot,
      legacyVideos: _legacyVideos,
    ),
  );

  /// Repeat the existing no-link/root checks immediately before the synchronous
  /// eviction/publication commit, so a new pin cannot interleave with deletes.
  File _aliasTargetSync(String relative) {
    _check();
    if (FileSystemEntity.typeSync(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const CatalogMediaException(
        'unsafe_cache',
        'Media cache path is invalid.',
      );
    }
    final resolvedRoot = root.resolveSymbolicLinksSync();
    final sameRoot = Platform.isWindows
        ? resolvedRoot.toLowerCase() == root.path.toLowerCase()
        : resolvedRoot == root.path;
    if (!sameRoot) {
      throw const CatalogMediaException(
        'unsafe_cache',
        'Media cache path is invalid.',
      );
    }
    var path = root.path;
    final parts = relative.split('/');
    for (var index = 0; index < parts.length; index++) {
      path = '$path${Platform.pathSeparator}${parts[index]}';
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.link ||
          (type != FileSystemEntityType.notFound &&
              type !=
                  (index == parts.length - 1
                      ? FileSystemEntityType.file
                      : FileSystemEntityType.directory))) {
        throw const CatalogMediaException(
          'unsafe_cache',
          'Media cache path is invalid.',
        );
      }
      if (type != FileSystemEntityType.notFound &&
          !_within(File(path).resolveSymbolicLinksSync(), root.path)) {
        throw const CatalogMediaException(
          'unsafe_cache',
          'Media cache path is invalid.',
        );
      }
    }
    return File(path);
  }

  void _touchVideo(File target) {
    // mtime is the persistent LRU record; no image or separate index is changed.
    target.setLastModifiedSync(_videoCache.nextUse());
  }

  @override
  Future<Uri?> cached(coach.PoseHubPackFile file) async {
    if (_isVideo(file)) return _videoCache.ordered(() => _cached(file));
    return _cached(file);
  }

  bool _isVideo(coach.PoseHubPackFile file) =>
      _videoPaths.containsKey(file.path);

  File _object(coach.PoseHubPackFile file) =>
      _content.file(file, video: _isVideo(file));

  Future<Uri?> _cached(coach.PoseHubPackFile file) async {
    if (_contentOnly) {
      final object = _object(file);
      return await catalogFileMatches(object, file) ? object.uri : null;
    }
    final target = await _target(file.path);
    if (!await catalogFileMatches(target, file)) {
      // A corrupt old alias must not be handed to a cache-only caller. If a
      // new pack does not have an alias yet, the verified object is enough.
      final object = _object(file);
      if (await target.exists() || !await catalogFileMatches(object, file)) {
        return null;
      }
      return _materializeAlias(file, object);
    }
    final object = await _adopt(target, file);
    if (_isVideo(file)) {
      _touchVideo(object);
      if (!FileSystemEntity.identicalSync(target.path, object.path)) {
        _touchVideo(target);
      }
    }
    return target.uri;
  }

  @override
  Future<Uri?> reusable(coach.PoseHubPackFile file) async {
    if (_isVideo(file)) return _videoCache.ordered(() => _reusable(file));
    return _reusable(file);
  }

  Future<Uri?> _reusable(coach.PoseHubPackFile file) async {
    final object = _object(file);
    if (await catalogFileMatches(object, file)) {
      if (_isVideo(file)) _touchVideo(object);
      return object.uri;
    }
    final legacy = await _content.findLegacy(file, _legacyTrainingRoots);
    if (legacy == null) return null;
    final adopted = await _adopt(legacy, file);
    if (_isVideo(file)) _touchVideo(adopted);
    return adopted.uri;
  }

  Future<File> _adopt(File source, coach.PoseHubPackFile file) async {
    final object = _object(file);
    if (!await catalogFileMatches(object, file)) {
      _check();
      _content.linkOrCopy(source, object);
    }
    return object;
  }

  @override
  Future<Uri> bundled(
    coach.PoseHubPackFile file,
    Uint8List bytes,
    void Function(int) onProgress,
    void Function() onVerifying,
  ) async {
    if (bytes.length != file.bytes) {
      throw const CatalogMediaException('size', 'Bundled media size mismatch.');
    }
    final target = _object(file);
    return _publish(file, target, Stream.value(bytes), onProgress, onVerifying);
  }

  @override
  Future<Uri> download(
    coach.PoseHubPackFile file,
    Uri url,
    void Function(int) onProgress,
    void Function() onVerifying, {
    void Function()? onFirstByte,
  }) async {
    _checkUrl(url, allowLocal);
    _check();
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..autoUncompress = false;
    _clients[client] = file.path;
    try {
      var current = url;
      for (var redirects = 0; ; redirects++) {
        _check();
        _checkUrl(current, allowLocal, redirect: redirects > 0);
        final request = await client.getUrl(current).timeout(timeout);
        request.followRedirects = false;
        // A fresh request receives only public headers, including across hosts.
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/octet-stream',
        );
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close().timeout(timeout);
        if (const [301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (redirects >= maxRedirects || location == null) {
            throw const CatalogMediaException(
              'redirect',
              'Media redirect limit reached.',
            );
          }
          final next = current.resolve(location);
          _checkUrl(next, allowLocal, redirect: true);
          var discarded = 0;
          await for (final chunk in response.timeout(timeout)) {
            discarded += chunk.length;
            if (discarded > 64 * 1024) {
              throw const CatalogMediaException(
                'redirect',
                'Media redirect response is invalid.',
              );
            }
          }
          current = next;
          continue;
        }
        if (response.statusCode != HttpStatus.ok) {
          throw const CatalogMediaException(
            'http',
            'Media server did not return a file.',
          );
        }
        if (response.contentLength >= 0 &&
            response.contentLength != file.bytes) {
          throw const CatalogMediaException(
            'size',
            'Media response size mismatch.',
          );
        }
        final target = _object(file);
        return await _publish(
          file,
          target,
          response.timeout(timeout),
          onProgress,
          onVerifying,
          onFirstByte: onFirstByte,
        );
      }
    } finally {
      client.close(force: true);
      _clients.remove(client);
    }
  }

  Future<Uri> _publish(
    coach.PoseHubPackFile file,
    File target,
    Stream<List<int>> input,
    void Function(int) onProgress,
    void Function() onVerifying, {
    void Function()? onFirstByte,
  }) async {
    _check();
    final temp = File(
      '${target.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}_${_random.nextInt(1 << 32)}.part',
    );
    RandomAccessFile? output;
    final result = _DigestResult();
    final hash = sha256.startChunkedConversion(result);
    var received = 0;
    try {
      await temp.create(exclusive: true);
      output = await temp.open(mode: FileMode.write);
      await for (final chunk in input) {
        if (received == 0 && chunk.isNotEmpty) onFirstByte?.call();
        _check();
        received += chunk.length;
        if (received > file.bytes) {
          throw const CatalogMediaException(
            'size',
            'Media exceeds its declared size.',
          );
        }
        hash.add(chunk);
        await output.writeFrom(chunk);
        onProgress(received);
      }
      hash.close();
      onVerifying();
      if (received != file.bytes) {
        throw const CatalogMediaException(
          'size',
          'Media download is incomplete.',
        );
      }
      if (result.value?.toString() != file.sha256) {
        throw const CatalogMediaException('sha256', 'Media checksum mismatch.');
      }
      await output.flush();
      await output.close();
      output = null;
      _check();
      if (_isVideo(file)) {
        return await _videoCache.ordered(() async {
          final published = _object(file);
          if (await catalogFileMatches(published, file)) {
            _touchVideo(published);
            return published.uri;
          }
          final entries = await _videoCache.publishedVideos();
          final destination = _object(file);
          _videoCache.makeRoom(
            entries,
            incoming: catalogVideoContentPath(file.sha256),
            incomingBytes: file.bytes,
          );
          temp.renameSync(destination.path);
          _touchVideo(destination);
          return destination.uri;
        });
      }
      // Preserve a winner from another request. Replacement only occurs after
      // all incoming bytes are validated.
      if (await catalogFileMatches(target, file)) return target.uri;
      await temp.rename(target.path);
      return target.uri;
    } finally {
      try {
        await output?.close();
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    }
  }

  @override
  Future<Uri> materialize(coach.PoseHubPackFile file, Uri source) async {
    final object = _object(file);
    if (!await catalogFileMatches(object, file)) {
      await _publish(
        file,
        object,
        File.fromUri(source).openRead(),
        (_) {},
        () {},
      );
    }
    if (_contentOnly) return object.uri;
    return _isVideo(file)
        ? _videoCache.ordered(() => _materializeAlias(file, object))
        : _materializeAlias(file, object);
  }

  Future<Uri> _materializeAlias(coach.PoseHubPackFile file, File object) async {
    final target = await _target(file.path, createParents: true);
    if (!await catalogFileMatches(target, file)) {
      _check();
      _content.linkOrCopy(object, _aliasTargetSync(file.path));
    }
    if (_isVideo(file)) _touchVideo(object);
    return target.uri;
  }

  @override
  void cancelVideoDownloads() {
    final videoPaths = videos.map((file) => file.path).toSet();
    for (final entry in _clients.entries.toList()) {
      if (videoPaths.contains(entry.value)) entry.key.close(force: true);
    }
  }

  @override
  Future<int> videoCacheBytes() async {
    return _videoCache.ordered(() async {
      _check();
      return _videoCache.bytes();
    });
  }

  @override
  Future<void> clearVideoCache() async {
    return _videoCache.ordered(_clearVideoCache);
  }

  Future<void> _clearVideoCache() async {
    _check();
    await _videoCache.clear();
    _check();
    if (videos.isEmpty) return;
    // Every video shares one content directory. Scan it once while holding
    // the publication queue, limiting cleanup to this catalogue's video paths.
    final owned = {
      for (final video in videos) catalogVideoContentPath(video.sha256),
    };
    final root = _videoCache.root;
    final content = _videoCache.safeFile(root, 'content/.path-check').parent;
    if (!await content.exists()) return;
    final part = RegExp(r'^(.+)\.\d+_\d+_\d+\.part$');
    await for (final entry in content.list(followLinks: false)) {
      if (entry is! File || !entry.path.endsWith('.part')) continue;
      final name = entry.uri.pathSegments.last;
      final filename = part.firstMatch(name)?.group(1);
      if (filename == null) continue;
      final path = 'content/$filename';
      // A peer can pin content during the asynchronous directory walk.
      if (!owned.contains(path) || _videoCache.pins.containsKey(path)) continue;
      _check();
      _videoCache.safeFile(root, 'content/$name').deleteSync();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _detachBudget();
    _detachContent();
    for (final token in _retained.keys.toList()) {
      _releaseVideo(token);
    }
    for (final client in _clients.keys.toList()) {
      client.close(force: true);
    }
  }
}

class _DigestResult implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
