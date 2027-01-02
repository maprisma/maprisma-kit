/// Shared Flutter UI widgets for Maprisma self-update and desktop compatibility hints:
/// - [UpdateHeaderButton]: compact header indicator + tooltip + action menu
/// - [UpdateSettingsSection]: COSMIC-style Settings section (schedule, compat toggle, status, actions)
/// - [showUpdateProgressDialog]: non-dismissable download/verify/install/restart dialog
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:maprisma_core_kit/clock.dart';
import 'package:maprisma_core_kit/update.dart';

import '../settings/settings_widgets.dart';
import '../style/style_extension.dart';
import 'update_strings.dart';

const _amberColor = Color(0xFFD97706);

enum _HeaderMenuAction { primary, releaseNotes, checkAgain, openSettings }

/// Compact header badge button shown when a newer release or desktop compatibility
/// notice affects the running app; hidden (`SizedBox.shrink()`) when everything is OK.
class UpdateHeaderButton extends StatefulWidget {
  const UpdateHeaderButton({
    super.key,
    required this.updater,
    this.onOpenSettings,
    this.language,
    this.compact = false,
    this.onExit,
  });

  final Updater updater;
  final VoidCallback? onOpenSettings;
  final String? language;

  /// When `true`, renders only the icon without the text label pill.
  final bool compact;

  /// Override process exit after self-update relaunch (for tests).
  final VoidCallback? onExit;

  @override
  State<UpdateHeaderButton> createState() => _UpdateHeaderButtonState();
}

class _UpdateHeaderButtonState extends State<UpdateHeaderButton> {
  late Stream<UpdateStatus> _statusStream;

  @override
  void initState() {
    super.initState();
    _statusStream = widget.updater.status;
  }

  @override
  void didUpdateWidget(covariant UpdateHeaderButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updater != widget.updater) {
      _statusStream = widget.updater.status;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = UpdateStrings.of(context, language: widget.language);
    return StreamBuilder<UpdateStatus>(
      stream: _statusStream,
      initialData: widget.updater.current,
      builder: (context, snapshot) {
        final status = snapshot.data ?? widget.updater.current;
        final hasUpdate = status.hasUpdate;
        final compatState = status.compat.state;
        final showCompat = compatState == CompatState.updateNeeded || compatState == CompatState.note;
        if (!hasUpdate && !showCompat) return const SizedBox.shrink();

        final scheme = Theme.of(context).colorScheme;
        final style = MaprismaStyleExtension.of(context);
        final bool isBreaking = status.compat.hits.any((h) => h.severity == 'breaking') ||
            status.compat.missingLibs.isNotEmpty;

        final IconData icon;
        final String label;
        final Color color;
        if (hasUpdate) {
          icon = Icons.arrow_circle_up;
          label = s.tr('Update available');
          color = scheme.primary;
        } else if (compatState == CompatState.updateNeeded) {
          icon = isBreaking ? Icons.error_outline : Icons.report_problem_outlined;
          label = s.tr('Update needed');
          color = isBreaking ? scheme.error : _amberColor;
        } else {
          icon = Icons.info_outline;
          label = s.tr('Compatibility note');
          color = _amberColor;
        }

        final tooltipText = _buildTooltip(s, status);
        final primaryLabel = _primaryActionLabel(s, status);

        return Tooltip(
          message: tooltipText,
          waitDuration: const Duration(milliseconds: 250),
          child: PopupMenuButton<_HeaderMenuAction>(
            key: const ValueKey('maprisma-update-header-button'),
            tooltip: '',
            onSelected: (action) => _handleMenuAction(context, s, status, action),
            itemBuilder: (context) => [
              PopupMenuItem<_HeaderMenuAction>(
                enabled: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      hasUpdate
                          ? s.trf('Update available: {0} -> {1}', [status.current, status.latest!.version])
                          : label,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (_compatSummary(status).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          _compatSummary(status),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              if (primaryLabel != null)
                PopupMenuItem<_HeaderMenuAction>(
                  key: const ValueKey('maprisma-update-menu-primary'),
                  value: _HeaderMenuAction.primary,
                  child: Row(
                    children: [
                      Icon(
                        status.action == UpdateAction.updateNow || status.action == UpdateAction.viaSettings
                            ? Icons.download
                            : Icons.open_in_new,
                        size: 16,
                        color: color,
                      ),
                      const SizedBox(width: 8),
                      Flexible(child: Text(primaryLabel, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
              if (status.latest?.releaseUrl != null)
                PopupMenuItem<_HeaderMenuAction>(
                  key: const ValueKey('maprisma-update-menu-notes'),
                  value: _HeaderMenuAction.releaseNotes,
                  child: Row(
                    children: [
                      const Icon(Icons.article_outlined, size: 16),
                      const SizedBox(width: 8),
                      Flexible(child: Text(s.tr('Release notes'), overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
              PopupMenuItem<_HeaderMenuAction>(
                key: const ValueKey('maprisma-update-menu-check'),
                value: _HeaderMenuAction.checkAgain,
                child: Row(
                  children: [
                    const Icon(Icons.refresh, size: 16),
                    const SizedBox(width: 8),
                    Flexible(child: Text(s.tr('Check again'), overflow: TextOverflow.ellipsis)),
                  ],
                ),
              ),
              if (widget.onOpenSettings != null)
                PopupMenuItem<_HeaderMenuAction>(
                  key: const ValueKey('maprisma-update-menu-settings'),
                  value: _HeaderMenuAction.openSettings,
                  child: Row(
                    children: [
                      const Icon(Icons.tune, size: 16),
                      const SizedBox(width: 8),
                      Flexible(child: Text(s.tr('Update settings…'), overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
            ],
            child: widget.compact
                ? Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(icon, size: 18, color: color),
                  )
                : Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(style.controlRadius),
                      border: Border.all(color: color.withValues(alpha: 0.45)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 15, color: color),
                        const SizedBox(width: 5),
                        Text(
                          label,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }

  Future<void> _handleMenuAction(
    BuildContext context,
    UpdateStrings s,
    UpdateStatus status,
    _HeaderMenuAction action,
  ) async {
    switch (action) {
      case _HeaderMenuAction.primary:
        await _triggerPrimaryAction(
          context,
          s,
          widget.updater,
          status,
          language: widget.language,
          onExit: widget.onExit,
        );
      case _HeaderMenuAction.releaseNotes:
        await widget.updater.openReleasePage();
      case _HeaderMenuAction.checkAgain:
        unawaited(widget.updater.checkNow(force: true));
      case _HeaderMenuAction.openSettings:
        widget.onOpenSettings?.call();
    }
  }
}

/// Reusable COSMIC-style Settings section for update schedule, compatibility hints,
/// current status, and Check now / Update now actions.
class UpdateSettingsSection extends StatefulWidget {
  const UpdateSettingsSection({
    super.key,
    required this.updater,
    this.language,
    this.title,
    this.onExit,
  });

  final Updater updater;
  final String? language;
  final String? title;
  final VoidCallback? onExit;

  @override
  State<UpdateSettingsSection> createState() => _UpdateSettingsSectionState();
}

class _UpdateSettingsSectionState extends State<UpdateSettingsSection> {
  UpdatePrefs _prefs = const UpdatePrefs();
  bool _loaded = false;
  late Stream<UpdateStatus> _statusStream;

  @override
  void initState() {
    super.initState();
    _statusStream = widget.updater.status;
    unawaited(_loadPrefs());
  }

  @override
  void didUpdateWidget(covariant UpdateSettingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updater != widget.updater) {
      _statusStream = widget.updater.status;
      _loaded = false;
      unawaited(_loadPrefs());
    }
  }

  Future<void> _loadPrefs() async {
    try {
      final p = await widget.updater.prefs();
      if (!mounted) return;
      setState(() {
        _prefs = p;
        _loaded = true;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _loaded = true);
    }
  }

  Future<void> _updatePrefs(UpdatePrefs next) async {
    final previous = _prefs;
    setState(() => _prefs = next);
    try {
      await widget.updater.setPrefs(next);
    } on Object {
      if (!mounted) return;
      setState(() => _prefs = previous);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = UpdateStrings.of(context, language: widget.language);
    final hasRepo = widget.updater.app.repo != null;
    return StreamBuilder<UpdateStatus>(
      stream: _statusStream,
      initialData: widget.updater.current,
      builder: (context, snapshot) {
        final status = snapshot.data ?? widget.updater.current;
        final primaryLabel = _primaryActionLabel(s, status);
        final statusLine = _statusHeadline(s, status);
        final details = <String>[
          if (status.checkedAt != null) s.trf('Last checked: {0}', [_formatCheckedAt(status.checkedAt!)])
          else s.tr('Never checked'),
          s.trf('Install mode: {0}', [switch (widget.updater.windowsInstall) {
            WindowsInstall.installer => 'Windows Setup',
            WindowsInstall.portable => 'Portable ZIP',
            WindowsInstall.managed => 'Maprisma Settings',
            null => _installModeLabel(s, status.mode),
          }]),
          if (_compatSummary(status).isNotEmpty) _compatSummary(status),
          if (status.error != null && status.error!.isNotEmpty) sanitizeCompatText(status.error!, maxLength: 200),
        ].join(' · ');

        return SettingsSection(
          key: const ValueKey('maprisma-update-settings-section'),
          title: widget.title ?? s.tr('Updates'),
          children: [
            if (hasRepo)
              SettingsChoice<UpdateSchedule>(
                key: const ValueKey('maprisma-update-schedule'),
                title: s.tr('Check for updates'),
                description: s.tr('Automatically check for new releases.'),
                value: _prefs.schedule,
                choices: [
                  (UpdateSchedule.off, s.tr('Off')),
                  (UpdateSchedule.startup, s.tr('On startup')),
                  (UpdateSchedule.daily, s.tr('Daily')),
                  (UpdateSchedule.weekly, s.tr('Weekly')),
                ],
                onChanged: _loaded ? (v) => unawaited(_updatePrefs(_prefs.copyWith(schedule: v))) : null,
              ),
            if (widget.updater.supportsDesktopCompatibility) SettingsToggle(
              key: const ValueKey('maprisma-update-compat-toggle'),
              title: s.tr('Desktop compatibility hints'),
              description: s.tr('Warn when a desktop or system upgrade affects this app.'),
              value: _prefs.compat,
              onChanged: _loaded ? (v) => unawaited(_updatePrefs(_prefs.copyWith(compat: v))) : null,
            ),
            SettingsItem(
              key: const ValueKey('maprisma-update-status-row'),
              title: statusLine,
              description: details,
              trailing: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton(
                    key: const ValueKey('maprisma-update-check-now'),
                    onPressed: status.checking ? null : () => unawaited(widget.updater.checkNow(force: true)),
                    child: status.checking
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(s.tr('Check now')),
                  ),
                  if (primaryLabel != null)
                    FilledButton(
                      key: const ValueKey('maprisma-update-action-now'),
                      onPressed: status.checking
                          ? null
                          : () => unawaited(
                                _triggerPrimaryAction(
                                  context,
                                  s,
                                  widget.updater,
                                  status,
                                  language: widget.language,
                                  onExit: widget.onExit,
                                ),
                              ),
                      child: Text(primaryLabel),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Shows a progress dialog while [Updater.updateNow] downloads, verifies, installs,
/// and relaunches the updated binary. Non-dismissable during active installation.
Future<void> showUpdateProgressDialog(
  BuildContext context,
  Updater updater, {
  String? language,
  VoidCallback? onExit,
  Clock? clock,
}) async {
  final windows = updater.windowsInstall;
  if (windows != null) {
    final s = UpdateStrings.of(context, language: language);
    final message = switch (windows) {
      WindowsInstall.installer => s.tr('windowsSetupPrompt'),
      WindowsInstall.managed => s.tr('windowsManagedPrompt'),
      WindowsInstall.portable => s.trf('windowsPortablePrompt', [updater.windowsUpdateFolder]),
    };
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.tr('Update now')),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.tr('Close'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.tr('Update now'))),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
  }
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _UpdateProgressDialog(
      updater: updater,
      language: language,
      onExit: onExit,
      clock: clock ?? systemClock,
    ),
  );
}

class _UpdateProgressDialog extends StatefulWidget {
  const _UpdateProgressDialog({required this.updater, this.language, this.onExit, this.clock = systemClock});

  final Updater updater;
  final Clock clock;
  final String? language;
  final VoidCallback? onExit;

  @override
  State<_UpdateProgressDialog> createState() => _UpdateProgressDialogState();
}

class _UpdateProgressDialogState extends State<_UpdateProgressDialog> {
  UpdateProgress _progress = const UpdateChecking();
  StreamSubscription<UpdateProgress>? _sub;
  bool _relaunching = false;
  bool _manualRestartRequired = false;
  int _lastDownloadPercent = -1;
  DateTime _lastDownloadEmit = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _sub = widget.updater.updateNow().listen(
      (p) {
        if (!mounted) return;
        if (p is UpdateDownloading) {
          // download progress is redrawn at most every 100 ms (or on a new percent)
          final now = widget.clock();
          final pct = p.total > 0 ? ((p.got / p.total).clamp(0.0, 1.0) * 100).round() : -1;
          final pctChanged = pct != _lastDownloadPercent;
          final elapsed = now.difference(_lastDownloadEmit) >= const Duration(milliseconds: 100);
          final complete = p.total > 0 && p.got >= p.total;
          if (!pctChanged && !elapsed && !complete && _progress is UpdateDownloading) {
            return;
          }
          _lastDownloadPercent = pct;
          _lastDownloadEmit = now;
        }
        setState(() => _progress = p);
        if (p is UpdateRestarting && !_relaunching) {
          _relaunching = true;
          unawaited(_finishAndRelaunch());
        }
      },
      onError: (Object e) {
        if (!mounted) return;
        setState(() => _progress = UpdateFailed('unexpected', sanitizeCompatText('$e', maxLength: 180)));
      },
      onDone: () {
        if (!mounted) return;
        if (_progress is! UpdateFailed && _progress is! UpdateRestarting) {
          setState(() => _progress = const UpdateFailed('interrupted'));
        }
      },
    );
  }

  Future<void> _finishAndRelaunch() async {
    try {
      final shouldExit = await widget.updater.relaunch();
      if (shouldExit) {
        final onExit = widget.onExit ?? widget.updater.onExit;
        if (onExit != null) {
          onExit();
        } else {
          exit(0);
        }
      } else {
        if (!mounted) return;
        setState(() => _manualRestartRequired = true);
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _progress = UpdateFailed('relaunch_failed', sanitizeCompatText('$e', maxLength: 180)));
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = UpdateStrings.of(context, language: widget.language);
    final scheme = Theme.of(context).colorScheme;
    final p = _progress;
    final isFailed = p is UpdateFailed;
    final canClose = isFailed || _manualRestartRequired;

    double? fraction;
    String message;
    if (_manualRestartRequired) {
      message = s.tr('Restart the app to finish.');
    } else {
      switch (p) {
        case UpdateChecking():
          message = s.tr('Checking…');
        case UpdateDownloading(:final got, :final total):
          if (total > 0) {
            fraction = (got / total).clamp(0.0, 1.0);
            final pct = (fraction * 100).round();
            message = s.trf('Downloading ({0}%)…', [pct]);
          } else {
            message = s.tr('Downloading update…');
          }
        case UpdateVerifying():
          message = s.tr('Verifying checksum…');
        case UpdateInstalling():
          message = s.tr('Installing update…');
        case UpdateRestarting():
          message = s.tr('Restarting…');
        case UpdateFailed(:final code, message: final detail):
          if (detail != null && detail.isNotEmpty) {
            message = sanitizeCompatText(detail, maxLength: 240);
          } else if (code == 'interrupted') {
            message = s.tr('Update did not complete.');
          } else {
            message = sanitizeCompatText(code, maxLength: 120);
          }
      }
    }

    final title = isFailed
        ? s.tr('Update failed')
        : (_manualRestartRequired ? s.tr('Update complete') : s.tr('Updating…'));

    return PopScope(
      canPop: canClose,
      child: AlertDialog(
        key: const ValueKey('maprisma-update-progress-dialog'),
        title: Text(title),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                message,
                style: isFailed ? TextStyle(color: scheme.error) : null,
              ),
              if (!canClose) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(value: fraction),
              ],
            ],
          ),
        ),
        actions: canClose
            ? [
                if (isFailed && widget.updater.current.latest?.releaseUrl != null)
                  TextButton(
                    onPressed: () => unawaited(widget.updater.openReleasePage()),
                    child: Text(s.tr('Open release page')),
                  ),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(s.tr('Close')),
                ),
              ]
            : null,
      ),
    );
  }
}

Future<void> _triggerPrimaryAction(
  BuildContext context,
  UpdateStrings s,
  Updater updater,
  UpdateStatus status, {
  String? language,
  VoidCallback? onExit,
}) async {
  switch (status.action) {
    case UpdateAction.updateNow:
      await showUpdateProgressDialog(context, updater, language: language, onExit: onExit);
    case UpdateAction.viaSettings:
      final messenger = ScaffoldMessenger.maybeOf(context);
      String message;
      try {
        await updater.launchSettingsUpdate();
        message = s.tr('Update started in Maprisma Settings.');
      } on Object {
        message = s.tr('Could not start the update in Maprisma Settings.');
      }
      if (messenger != null && messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      }
    case UpdateAction.openReleasePage:
      await updater.openReleasePage();
    case UpdateAction.pacmanHint:
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(s.tr('Update with your system package manager (e.g. sudo pacman -Syu).'))),
        );
    case UpdateAction.none:
      if (status.latest?.releaseUrl != null) {
        await updater.openReleasePage();
      }
  }
}

String? _primaryActionLabel(UpdateStrings s, UpdateStatus status) => switch (status.action) {
  UpdateAction.updateNow => s.tr('Update now'),
  UpdateAction.viaSettings => s.tr('Update now'),
  UpdateAction.openReleasePage => s.tr('Open release page'),
  UpdateAction.pacmanHint => s.tr('How to update'),
  UpdateAction.none => null,
};

String _statusHeadline(UpdateStrings s, UpdateStatus status) {
  if (status.checking) return s.tr('Checking…');
  if (status.hasUpdate) {
    return s.trf('Version {0} · Update {1} available', [status.current, status.latest!.version]);
  }
  if (status.compat.state == CompatState.updateNeeded) {
    return s.trf('Version {0} · Update needed', [status.current]);
  }
  if (status.compat.state == CompatState.note) {
    return s.trf('Version {0} · Compatibility note', [status.current]);
  }
  if (status.error != null) return s.trf('Version {0} · Update check failed', [status.current]);
  return s.trf('Version {0} · Up to date', [status.current]);
}

String _compatSummary(UpdateStatus status) {
  final parts = <String>[
    if (status.compat.missingLibs.isNotEmpty) status.compat.missingLibs.join(', '),
    for (final h in status.compat.hits)
      if (h.hint.isNotEmpty && h.hint != h.title) '${h.title}: ${h.hint}' else h.title,
  ];
  return parts.join('\n');
}

String _buildTooltip(UpdateStrings s, UpdateStatus status) {
  final lines = <String>[];
  final compatText = _compatSummary(status);
  if (status.hasUpdate) {
    lines.add(s.trf('Update available: {0} -> {1}', [status.current, status.latest!.version]));
    if (compatText.isNotEmpty) {
      lines.add(s.trf('Fixes compatibility issue: {0}', [compatText]));
    }
  } else if (status.compat.state == CompatState.updateNeeded) {
    lines.add(s.tr('Update needed'));
    if (compatText.isNotEmpty) lines.add(compatText);
  } else if (status.compat.state == CompatState.note) {
    lines.add(s.tr('Compatibility note'));
    if (compatText.isNotEmpty) lines.add(compatText);
  }
  return lines.join('\n');
}

String _installModeLabel(UpdateStrings s, InstallMode mode) => switch (mode) {
  InstallMode.appImage => s.tr('AppImage'),
  InstallMode.userTarball => s.tr('User install'),
  InstallMode.system => s.tr('System package'),
  InstallMode.dev => s.tr('Development build'),
  InstallMode.unknown => s.tr('Unknown'),
};

String _formatCheckedAt(DateTime dt) {
  final local = dt.toLocal();
  final y = local.year.toString().padLeft(4, '0');
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm';
}
