import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../settings/settings_widgets.dart';
import 'tray_strings.dart';

/// Current Windows tray and startup state reported by the native runner.
@immutable
class WindowsTrayState {
  const WindowsTrayState({
    required this.trayEnabled,
    required this.autostartEnabled,
    required this.supported,
  });

  const WindowsTrayState.unsupported()
      : trayEnabled = false,
        autostartEnabled = false,
        supported = false;

  final bool trayEnabled;
  final bool autostartEnabled;
  final bool supported;

  factory WindowsTrayState.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const WindowsTrayState.unsupported();
    return WindowsTrayState(
      trayEnabled: map['trayEnabled'] == true,
      autostartEnabled: map['autostartEnabled'] == true,
      supported: map['supported'] != false,
    );
  }
}

/// Bridge to the Windows runner's `'maprisma/tray'` [MethodChannel].
class WindowsTrayClient {
  const WindowsTrayClient([this.channel = const MethodChannel('maprisma/tray')]);

  static const defaultClient = WindowsTrayClient();

  final MethodChannel channel;

  Future<WindowsTrayState> getState() => _invokeState('getState');

  Future<WindowsTrayState> setTrayEnabled(bool enabled) =>
      _invokeState('setTrayEnabled', enabled);

  Future<WindowsTrayState> setAutostartEnabled(bool enabled) =>
      _invokeState('setAutostartEnabled', enabled);

  Future<bool> shouldHideOnClose() async {
    if (!Platform.isWindows) return false;
    try {
      return (await channel.invokeMethod<bool>('shouldHideOnClose')) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> setLabels({required String open, required String quit}) async {
    try {
      await channel.invokeMethod<void>('setLabels', {
        'open': open,
        'quit': quit,
      });
    } on MissingPluginException {
      // Unsupported runner or tests.
    } on PlatformException {
      // Ignore.
    }
  }

  Future<void> show() => _call('show');
  Future<void> hide() => _call('hide');
  Future<void> quit() => _call('quit');

  Future<void> _call(String method) async {
    try {
      await channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // Unsupported runner or tests.
    } on PlatformException {
      // Ignore.
    }
  }

  Future<WindowsTrayState> _invokeState(String method, [Object? arg]) async {
    try {
      final result = await channel.invokeMethod<Map<Object?, Object?>>(method, arg);
      return WindowsTrayState.fromMap(result);
    } on MissingPluginException {
      return const WindowsTrayState.unsupported();
    } on PlatformException {
      return const WindowsTrayState.unsupported();
    }
  }
}

/// Shared Windows tray + autostart settings rows.
///
/// Renders nothing (`SizedBox.shrink()`) on non-Windows platforms unless [forceShowForTest] is `true`.
class WindowsTraySettingsSection extends StatelessWidget {
  const WindowsTraySettingsSection({
    super.key,
    this.language,
    this.appTitle,
    this.client = WindowsTrayClient.defaultClient,
    this.forceShowForTest = false,
  });

  final String? language;
  final String? appTitle;
  final WindowsTrayClient client;
  final bool forceShowForTest;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isWindows && !forceShowForTest) {
      return const SizedBox.shrink();
    }
    final strings = TrayStrings.of(context, language: language);
    return WindowsTraySettingsItems(
      language: language,
      appTitle: appTitle,
      client: client,
      forceShowForTest: forceShowForTest,
      builder: (context, items) => SettingsSection(
        title: strings.tr('Tray icon'),
        children: items,
      ),
    );
  }
}

/// Builds the two Windows tray toggles (`Permanent tray icon` and `Autostart as tray icon`)
/// either inside a custom [builder] or as a [Column] (for non-`SettingsSection` layouts).
class WindowsTraySettingsItems extends StatefulWidget {
  const WindowsTraySettingsItems({
    super.key,
    this.language,
    this.appTitle,
    this.client = WindowsTrayClient.defaultClient,
    this.useListTile = false,
    this.forceShowForTest = false,
    this.onTextRecorded,
    this.builder,
  });

  final String? language;
  final String? appTitle;
  final WindowsTrayClient client;
  final bool useListTile;
  final bool forceShowForTest;
  final void Function(String text)? onTextRecorded;
  final Widget Function(BuildContext context, List<Widget> items)? builder;

  @override
  State<WindowsTraySettingsItems> createState() =>
      _WindowsTraySettingsItemsState();
}

class _WindowsTraySettingsItemsState extends State<WindowsTraySettingsItems> {
  WindowsTrayState _state = const WindowsTrayState.unsupported();
  bool _loaded = false;
  bool _busy = false;
  String? _error;
  String? _syncedOpen;
  String? _syncedQuit;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!Platform.isWindows && !widget.forceShowForTest) return;
    final state = await widget.client.getState();
    if (!mounted) return;
    setState(() {
      _state = state;
      _loaded = true;
    });
    if (state.supported) {
      unawaited(_syncLabels());
    }
  }

  Future<void> _syncLabels() async {
    if (!mounted) return;
    final s = TrayStrings.of(context, language: widget.language);
    final openBase = s.tr('Open');
    final open = widget.appTitle == null || widget.appTitle!.isEmpty
        ? openBase
        : '$openBase – ${widget.appTitle}';
    final quit = s.tr('Quit');
    if (open == _syncedOpen && quit == _syncedQuit) return;
    _syncedOpen = open;
    _syncedQuit = quit;
    await widget.client.setLabels(open: open, quit: quit);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_state.supported) {
      unawaited(_syncLabels());
    }
  }

  @override
  void didUpdateWidget(covariant WindowsTraySettingsItems oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.language != widget.language ||
            oldWidget.appTitle != widget.appTitle) &&
        _state.supported) {
      unawaited(_syncLabels());
    }
  }

  Future<void> _toggleTray(bool value) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final next = await widget.client.setTrayEnabled(value);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (next.supported) {
        _state = next;
      } else {
        _error = TrayStrings.of(context, language: widget.language)
            .tr('Could not update the tray setting.');
      }
    });
  }

  Future<void> _toggleAutostart(bool value) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final next = await widget.client.setAutostartEnabled(value);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (next.supported) {
        _state = next;
      } else {
        _error = TrayStrings.of(context, language: widget.language)
            .tr('Could not update the tray setting.');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isWindows && !widget.forceShowForTest) {
      return const SizedBox.shrink();
    }
    if (!_loaded || !_state.supported) {
      return const SizedBox.shrink();
    }
    final s = TrayStrings.of(context, language: widget.language);
    final trayTitle = s.tr('Permanent tray icon');
    final trayDesc =
        s.tr('Keep the app icon in the system tray when the window is closed.');
    final autoTitle = s.tr('Autostart as tray icon');
    final autoDesc =
        s.tr('Start silently in the system tray when signing in to Windows.');
    widget.onTextRecorded?.call(trayTitle);
    widget.onTextRecorded?.call(trayDesc);
    widget.onTextRecorded?.call(autoTitle);
    widget.onTextRecorded?.call(autoDesc);

    final disabled = !_loaded || _busy;
    final items = <Widget>[
      if (widget.useListTile) ...[
        SwitchListTile(
          key: const ValueKey('settings-windows-tray-permanent'),
          title: Text(trayTitle),
          subtitle: Text(trayDesc),
          value: _state.trayEnabled,
          onChanged: disabled ? null : _toggleTray,
        ),
        SwitchListTile(
          key: const ValueKey('settings-windows-tray-autostart'),
          title: Text(autoTitle),
          subtitle: Text(autoDesc),
          value: _state.autostartEnabled,
          onChanged: disabled ? null : _toggleAutostart,
        ),
      ] else ...[
        SettingsToggle(
          key: const ValueKey('settings-windows-tray-permanent'),
          title: trayTitle,
          description: trayDesc,
          value: _state.trayEnabled,
          onChanged: disabled ? null : _toggleTray,
        ),
        SettingsToggle(
          key: const ValueKey('settings-windows-tray-autostart'),
          title: autoTitle,
          description: autoDesc,
          value: _state.autostartEnabled,
          onChanged: disabled ? null : _toggleAutostart,
        ),
      ],
      if (_error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Text(
            _error!,
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: Theme.of(context).colorScheme.error),
          ),
        ),
    ];

    if (widget.builder != null) {
      return widget.builder!(context, items);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: items,
    );
  }
}
