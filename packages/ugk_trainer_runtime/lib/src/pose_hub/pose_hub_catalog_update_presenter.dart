import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ugk_coach/ugk_coach.dart' as coach;

import '../ui/trainer_theme.dart';
import 'pose_hub_catalog_update_controller.dart';

typedef _UpdatePresentation = ({
  coach.PoseHubDisplayUpdateProgress? progress,
  PoseHubCatalogActivation? activation,
});
typedef _DialogView = (_UpdatePresentation, TrainerTheme, String?);

/// Checks for catalogue updates on launch and resume, and presents their state
/// on the root navigator. Place it below a Navigator in the app shell.
///
/// The app owns [controller] and its lifetime. Pass the current [theme] to
/// match the app, or use [dialogBuilder] to supply a different layout.
class PoseHubCatalogUpdatePresenter extends StatefulWidget {
  const PoseHubCatalogUpdatePresenter({
    super.key,
    required this.controller,
    required this.theme,
    required this.child,
    this.languageTag,
    this.dialogBuilder,
  });

  final PoseHubCatalogUpdateController controller;
  final TrainerTheme theme;
  final Widget child;
  final String? languageTag;

  /// Wrap or replace the default dialog. Its public fields provide the current
  /// status, actions, theme, and locale for a custom layout.
  final Widget Function(BuildContext, PoseHubCatalogUpdateDialog)?
  dialogBuilder;

  @override
  State<PoseHubCatalogUpdatePresenter> createState() =>
      _PoseHubCatalogUpdatePresenterState();
}

class _PoseHubCatalogUpdatePresenterState
    extends State<PoseHubCatalogUpdatePresenter>
    with WidgetsBindingObserver {
  StreamSubscription<coach.PoseHubDisplayUpdateProgress>? _progressSubscription;
  StreamSubscription<PoseHubCatalogActivation>? _activationSubscription;
  _UpdatePresentation _latest = (progress: null, activation: null);
  String? _dismissedVersion;
  DialogRoute<void>? _route;
  ValueNotifier<_DialogView>? _routeState;
  bool _syncScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listen();
  }

  @override
  void didUpdateWidget(PoseHubCatalogUpdatePresenter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _stopListening();
      _latest = (progress: null, activation: null);
      _dismissedVersion = null;
      _listen();
    }
    _scheduleRouteSync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.controller.maybeCheck());
    }
  }

  void _listen() {
    final controller = widget.controller;
    _progressSubscription = controller.displayProgress.listen((progress) {
      if (progress.phase == coach.PoseHubDisplayUpdatePhase.completed) {
        _latest = (progress: null, activation: _latest.activation);
        _dismissedVersion = null;
      } else {
        _latest = (progress: progress, activation: null);
      }
      _scheduleRouteSync();
    });
    _activationSubscription = controller.activations.listen((activation) {
      _latest = (progress: null, activation: activation);
      _dismissedVersion = null;
      _scheduleRouteSync();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.controller == controller) {
        unawaited(controller.maybeCheck());
      }
    });
  }

  void _stopListening() {
    unawaited(_progressSubscription?.cancel());
    unawaited(_activationSubscription?.cancel());
  }

  void _scheduleRouteSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (mounted) _syncRoute();
    });
    binding.ensureVisualUpdate();
  }

  void _syncRoute() {
    final progress = _latest.progress;
    if (progress == null && _latest.activation == null) {
      final route = _route;
      _route = null;
      _routeState = null;
      _close(route);
      return;
    }
    if (_dismissedVersion != null && _dismissedVersion == progress?.version) {
      return;
    }
    final view = (_latest, widget.theme, widget.languageTag);
    if (_routeState case final state?) {
      state.value = view;
      return;
    }

    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    if (navigator == null) return;
    final state = ValueNotifier(view);
    late final DialogRoute<void> route;
    route = DialogRoute<void>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierColor: Colors.black.withValues(
        alpha: widget.theme.isDark ? .58 : .40,
      ),
      builder: (context) => ValueListenableBuilder(
        valueListenable: state,
        builder: (context, view, _) {
          final (status, theme, languageTag) = view;
          final dialog = PoseHubCatalogUpdateDialog(
            theme: theme,
            progress: status.progress,
            activation: status.activation,
            onClose: () => _close(route),
            onRetry: () async {
              if (mounted) await widget.controller.checkNow();
            },
            languageTag: languageTag,
          );
          return widget.dialogBuilder?.call(context, dialog) ?? dialog;
        },
      ),
    );
    _route = route;
    _routeState = state;
    unawaited(
      navigator.push(route).then((_) {
        if (!identical(_route, route)) return;
        _route = null;
        _routeState = null;
        final (shown, _, _) = state.value;
        if (shown.activation != null &&
            _latest.activation == shown.activation) {
          _latest = (progress: _latest.progress, activation: null);
        }
        _dismissedVersion = shown.progress?.version;
        _scheduleRouteSync();
      }),
    );
    unawaited(route.completed.whenComplete(state.dispose));
  }

  static void _close(DialogRoute<void>? route) {
    if (route == null || !route.isActive) return;
    final navigator = route.navigator;
    if (route.isCurrent) {
      navigator?.pop();
    } else {
      navigator?.removeRoute(route);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopListening();
    final route = _route;
    _route = null;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close(route));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The default [TrainerTheme] dialog for download, retry, and activation.
class PoseHubCatalogUpdateDialog extends StatefulWidget {
  const PoseHubCatalogUpdateDialog({
    super.key,
    required this.theme,
    required this.onClose,
    required this.onRetry,
    this.progress,
    this.activation,
    this.languageTag,
  }) : assert(progress != null || activation != null);

  final TrainerTheme theme;
  final coach.PoseHubDisplayUpdateProgress? progress;
  final PoseHubCatalogActivation? activation;
  final VoidCallback onClose;
  final Future<void> Function() onRetry;
  final String? languageTag;

  @override
  State<PoseHubCatalogUpdateDialog> createState() =>
      _PoseHubCatalogUpdateDialogState();
}

class _PoseHubCatalogUpdateDialogState
    extends State<PoseHubCatalogUpdateDialog> {
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    try {
      await widget.onRetry();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final progress = widget.progress;
    final activated = widget.activation;
    final failed = progress?.phase == coach.PoseHubDisplayUpdatePhase.failed;
    final language =
        widget.languageTag ?? Localizations.localeOf(context).languageCode;
    final zh = language.toLowerCase().split(RegExp('[-_]')).first == 'zh';
    final title = activated == null
        ? (zh ? '更新动作库' : 'Update action library')
        : (zh ? '动作库已更新' : 'Action library updated');
    Widget content;
    if (activated != null) {
      content = Text(
        zh
            ? '已更新到 ${activated.version}，共 ${activated.count} 个动作'
            : 'Updated to ${activated.version} with ${activated.count} actions.',
      );
    } else if (failed) {
      content = Text(
        zh
            ? '动作库更新未生效，仍可使用当前目录。'
            : 'The update did not take effect. You can still use the current action library.',
      );
    } else {
      final value = progress!;
      final fraction = !value.totalsKnown
          ? null
          : value.totalBytes > 0
          ? (value.receivedBytes / value.totalBytes).clamp(0.0, 1.0)
          : value.totalFiles > 0
          ? (value.completedFiles / value.totalFiles).clamp(0.0, 1.0)
          : 1.0;
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value.version),
          const SizedBox(height: TrainerSpace.x3),
          LinearProgressIndicator(
            value: fraction,
            color: theme.accent,
            backgroundColor: theme.track,
            semanticsLabel: title,
          ),
          if (fraction != null) ...[
            const SizedBox(height: TrainerSpace.x2),
            Text(
              zh
                  ? '${(fraction * 100).floor()}% · ${value.completedFiles}/${value.totalFiles} 个文件'
                  : '${(fraction * 100).floor()}% · ${value.completedFiles}/${value.totalFiles} files',
              style: theme.label,
            ),
            Text(
              '${_formatBytes(value.receivedBytes)} / ${_formatBytes(value.totalBytes)}',
              style: theme.label,
            ),
          ],
        ],
      );
    }
    return AlertDialog(
      backgroundColor: theme.surface,
      surfaceTintColor: Colors.transparent,
      scrollable: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(theme.radius),
        side: BorderSide(color: theme.border),
      ),
      title: Text(title, style: theme.title),
      content: Semantics(
        liveRegion: true,
        child: DefaultTextStyle(style: theme.body, child: content),
      ),
      actions: [
        if (activated == null)
          TextButton(
            onPressed: widget.onClose,
            style: TextButton.styleFrom(foregroundColor: theme.accentText),
            child: Text(zh ? '关闭' : 'Close'),
          ),
        if (failed || activated != null)
          FilledButton(
            onPressed: failed ? (_retrying ? null : _retry) : widget.onClose,
            style: FilledButton.styleFrom(
              backgroundColor: theme.accent,
              foregroundColor: theme.onAccent,
            ),
            child: Text(failed ? (zh ? '重试' : 'Retry') : (zh ? '完成' : 'Done')),
          ),
      ],
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
