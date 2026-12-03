import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ugk_coach/ugk_coach.dart' as coach;

import 'pose_hub_action_library.dart';
import 'pose_hub_catalog_channel.dart';
import 'pose_hub_catalog_updater.dart';

/// The verified catalog that the host has installed in its running UI.
final class PoseHubCatalogActivation {
  const PoseHubCatalogActivation(this.catalog);

  final coach.PoseHubAppTestCatalog catalog;
  String get version => poseHubPackVersionOf(catalog);
  int get count => catalog.allActions.length;
}

/// Runs a verified update and waits for the app to publish it in memory.
///
/// Load the initial catalog from the same [PoseHubCatalogUpdater.store]
/// before checking. [activateCatalog] should publish the catalog to the
/// host's list, search, filters and details together, keeping any app-specific
/// visibility rules in the app. Complete it only after the switch has taken
/// effect, or throw to keep the previous view and offer a retry.
///
/// Use [PoseHubCatalogUpdater.withPersistentAssets] for display progress and
/// verified local artwork. A custom UI can subscribe to [displayProgress]
/// and [activations] before calling [maybeCheck] on startup and resume.
final class PoseHubCatalogUpdateController {
  PoseHubCatalogUpdateController({
    required this.updater,
    required this.activateCatalog,
    this.onOutcome,
  }) {
    _download = updater.displayProgress.listen((event) {
      if (event.phase != coach.PoseHubDisplayUpdatePhase.completed) {
        _emit(event);
      }
    });
    _verified = updater.catalogChanges.listen((catalog) {
      _pendingCatalog = catalog;
    });
  }

  final PoseHubCatalogUpdater updater;
  final Future<void> Function(coach.PoseHubAppTestCatalog) activateCatalog;

  /// Observes each finished check, including unchanged and throttled checks.
  final void Function(PoseHubCatalogUpdateOutcome)? onOutcome;
  late final StreamSubscription<coach.PoseHubDisplayUpdateProgress> _download;
  late final StreamSubscription<coach.PoseHubAppTestCatalog> _verified;
  final _progress =
      StreamController<coach.PoseHubDisplayUpdateProgress>.broadcast();
  final _activations = StreamController<PoseHubCatalogActivation>.broadcast();
  Future<PoseHubCatalogUpdateOutcome>? _running;
  coach.PoseHubDisplayUpdateProgress? _latest;
  coach.PoseHubAppTestCatalog? _pendingCatalog;
  bool _disposed = false;

  /// Download progress, failure, and completion after host activation.
  Stream<coach.PoseHubDisplayUpdateProgress> get displayProgress =>
      _progress.stream;

  /// New activations only. Opening the existing cache does not emit a result.
  Stream<PoseHubCatalogActivation> get activations => _activations.stream;

  /// Checks on launch or resume using the updater's existing interval.
  /// A host activation failure stays visible until the user retries it.
  Future<PoseHubCatalogUpdateOutcome> maybeCheck() => _run(force: false);

  /// Retries a verified catalog locally or starts a fresh network check.
  Future<PoseHubCatalogUpdateOutcome> checkNow() => _run(force: true);

  Future<PoseHubCatalogUpdateOutcome> _run({required bool force}) {
    if (_disposed) return Future.value(PoseHubCatalogUpdateOutcome.throttled);
    return _running ??= _check(force)
        .then((outcome) {
          if (!_disposed) onOutcome?.call(outcome);
          return outcome;
        })
        .whenComplete(() => _running = null);
  }

  Future<PoseHubCatalogUpdateOutcome> _check(bool force) async {
    try {
      if (_pendingCatalog != null && !force) {
        return PoseHubCatalogUpdateOutcome.throttled;
      }
      final outcome = _pendingCatalog != null
          ? PoseHubCatalogUpdateOutcome.updated
          : await (force ? updater.checkNow() : updater.maybeCheck());
      if (_disposed) return outcome;
      if (outcome == PoseHubCatalogUpdateOutcome.updated) {
        final catalog =
            _pendingCatalog ?? await readVerifiedPoseHubCatalog(updater.store);
        if (_disposed) return outcome;
        if (catalog == null) {
          throw StateError('The verified action catalog could not be read.');
        }
        _pendingCatalog = catalog;
        if (_latest?.phase != coach.PoseHubDisplayUpdatePhase.downloading) {
          _finish(
            coach.PoseHubDisplayUpdatePhase.downloading,
            version: poseHubPackVersionOf(catalog),
          );
        }
        await activateCatalog(catalog);
        if (_disposed) return outcome;
        _pendingCatalog = null;
        PoseHubActionLibrary.resetForNextSession();
        final result = PoseHubCatalogActivation(catalog);
        _finish(
          coach.PoseHubDisplayUpdatePhase.completed,
          version: result.version,
        );
        _activations.add(result);
      } else if (outcome == PoseHubCatalogUpdateOutcome.failed) {
        // Pointer failures have no SDK transfer event because the pack is
        // still unknown. They still need a visible retry.
        if (_latest?.phase != coach.PoseHubDisplayUpdatePhase.failed) {
          _finish(coach.PoseHubDisplayUpdatePhase.failed);
        }
      } else if (outcome != PoseHubCatalogUpdateOutcome.throttled &&
          _latest != null) {
        // The pointer can be withdrawn while a failing update is on screen.
        _finish(coach.PoseHubDisplayUpdatePhase.completed);
      }
      return outcome;
    } catch (error) {
      debugPrint('PoseHub catalogue activation failed: $error');
      _finish(coach.PoseHubDisplayUpdatePhase.failed, error: '$error');
      return PoseHubCatalogUpdateOutcome.failed;
    }
  }

  void _emit(coach.PoseHubDisplayUpdateProgress event) {
    if (_disposed) return;
    _latest = event.phase == coach.PoseHubDisplayUpdatePhase.completed
        ? null
        : event;
    _progress.add(event);
  }

  void _finish(
    coach.PoseHubDisplayUpdatePhase phase, {
    String? version,
    String? error,
  }) {
    final previous = _latest;
    _emit(
      coach.PoseHubDisplayUpdateProgress(
        phase: phase,
        version: version ?? previous?.version ?? '',
        totalFiles: previous?.totalFiles ?? 0,
        completedFiles: previous?.completedFiles ?? 0,
        totalBytes: previous?.totalBytes ?? 0,
        receivedBytes: previous?.receivedBytes ?? 0,
        totalsKnown: previous?.totalsKnown ?? false,
        error: error,
      ),
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _download.cancel();
    await _verified.cancel();
    await _progress.close();
    await _activations.close();
  }
}
