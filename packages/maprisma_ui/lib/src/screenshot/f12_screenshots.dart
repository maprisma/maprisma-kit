import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_core_kit/screenshot.dart';

import 'screenshot_strings.dart';

/// F12 → a PNG of the whole window (dialogs included) in `~/Pictures/<appName>` (or [folder]),
/// then [ScreenshotNoteDialog] asks what is wrong and keeps the answer next to the picture as
/// `.txt` — the family's F12 as Maprisma Chords, Mail and Price Watch have it.
///
/// Wire it like this: `MaterialApp(navigatorKey: navigator, scaffoldMessengerKey: messenger,
/// builder: (context, child) => RepaintBoundary(key: windowShot, child: …))`, [attach] in
/// `initState`, [detach] in `dispose`. Plain F12 only (no Ctrl/Shift/Alt/Super); [enabled]
/// (e.g. `settings['screenshot_key'] != false`) is asked on every key press. One shot at a time.
final class F12Screenshots {
  F12Screenshots({
    required this.windowShot,
    required this.navigator,
    required this.messenger,
    required this.appName,
    required this.filePrefix,
    this.folder,
    this.enabled,
    this.language,
  });

  /// The [RepaintBoundary] around the whole app (`MaterialApp.builder`).
  final GlobalKey windowShot;
  final GlobalKey<NavigatorState> navigator;
  final GlobalKey<ScaffoldMessengerState> messenger;

  /// Folder name under `~/Pictures` (`Maprisma Chords`).
  final String appName;

  /// File name start (`maprisma-chords` → `maprisma-chords-<stamp>.png`).
  final String filePrefix;

  /// Where the pictures go instead of `~/Pictures/<appName>` (tests); asked on every shot.
  final String? Function()? folder;

  /// Whether F12 is on (asked on every key press); null: always.
  final bool Function()? enabled;

  /// The interface language; null: the app's locale.
  final String Function()? language;

  bool _shooting = false;
  bool _attached = false;
  bool _detached = false;

  /// Whether a shot (or its note dialog) is in progress.
  bool get shooting => _shooting;

  /// Starts listening for F12 (HardwareKeyboard).
  void attach() {
    if (_attached || _detached) return;
    _attached = true;
    HardwareKeyboard.instance.addHandler(handleKey);
  }

  /// Stops listening; no snack bar is shown afterwards.
  void detach() {
    _detached = true;
    if (!_attached) return;
    _attached = false;
    HardwareKeyboard.instance.removeHandler(handleKey);
  }

  /// The key handler: plain F12 down takes a screenshot and is handled.
  bool handleKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.f12) return false;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isShiftPressed || keys.isAltPressed || keys.isMetaPressed) return false;
    if (enabled?.call() == false) return false;
    unawaited(take());
    return true;
  }

  ScreenshotStrings _strings() {
    final code = language?.call();
    final context = navigator.currentContext ?? windowShot.currentContext;
    if (code != null || context == null) return ScreenshotStrings(code ?? 'en');
    return ScreenshotStrings.of(context);
  }

  void _toast(String text) {
    if (_detached) return;
    messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));
  }

  static String _why(Object error) => switch (error) {
    FileSystemException(:final osError?) => osError.message,
    FileSystemException(:final message) => message,
    _ => '$error',
  };

  /// Takes the picture, asks for the note and saves it. Errors become a snack bar.
  Future<void> take() async {
    if (_shooting) return;
    _shooting = true;
    String path;
    try {
      final context = windowShot.currentContext;
      final boundary = context?.findRenderObject();
      if (boundary is! RenderRepaintBoundary || !boundary.hasSize || boundary.size.isEmpty) {
        throw _Nothing(_strings().tr('The window drew nothing.'));
      }
      final ratio = context != null && context.mounted ? View.maybeOf(context)?.devicePixelRatio ?? 1.0 : 1.0;
      final image = await boundary.toImage(pixelRatio: ratio);
      final ByteData? png;
      try {
        png = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (png == null) throw _Nothing(_strings().tr('The window drew nothing.'));
      path = saveScreenshot(
        folder?.call() ?? screenshotFolder(appName: appName),
        png.buffer.asUint8List(),
        filePrefix: filePrefix,
      );
    } on Object catch (e) {
      _shooting = false;
      _toast(_strings().trf('The screenshot could not be saved: {0}', [_why(e)]));
      return;
    }
    try {
      final where = navigator.currentContext;
      if (where != null && where.mounted && !_detached) {
        final code = language?.call();
        final note = await showDialog<String>(
          context: where,
          builder: (_) => ScreenshotNoteDialog(path: path, language: code),
        );
        try {
          saveScreenshotNote(path, note ?? '');
        } on Object catch (e) {
          _toast(_strings().trf('The note could not be saved: {0}', [_why(e)]));
        }
      }
    } finally {
      _shooting = false;
    }
  }
}

/// "The window drew nothing." without StateError's "Bad state: " in front.
final class _Nothing implements Exception {
  const _Nothing(this.text);
  final String text;
  @override
  String toString() => text;
}

/// "Screenshot saved": where, and a field for what is wrong (Done, Enter and Esc keep the text).
class ScreenshotNoteDialog extends StatefulWidget {
  const ScreenshotNoteDialog({super.key, required this.path, this.language});

  final String path;

  /// The interface language; null: the app's locale.
  final String? language;

  @override
  State<ScreenshotNoteDialog> createState() => _ScreenshotNoteDialogState();
}

class _ScreenshotNoteDialogState extends State<ScreenshotNoteDialog> {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _done() => Navigator.pop(context, _note.text);

  @override
  Widget build(BuildContext context) {
    final s = ScreenshotStrings.of(context, language: widget.language);
    return PopScope<String>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _done();
      },
      child: AlertDialog(
        title: Text(s.tr('Screenshot saved')),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(s.trf('Saved as {0}', [homeShort(widget.path)])),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('screenshot-note'),
                controller: _note,
                autofocus: true,
                maxLength: screenshotNoteLimit,
                decoration: InputDecoration(hintText: s.tr('What is wrong? (optional)'), counterText: ''),
                onSubmitted: (_) => _done(),
              ),
            ],
          ),
        ),
        actions: [FilledButton(onPressed: _done, child: Text(s.tr('Done')))],
      ),
    );
  }
}
