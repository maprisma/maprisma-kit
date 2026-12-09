import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_ui/screenshot.dart';

/// A window wired like Chords / Mail / Price Watch: navigator + messenger keys and the
/// RepaintBoundary in MaterialApp.builder.
class _Shot {
  _Shot(this.folder, {this.on = true, this.language, this.locale = 'en'});
  final String folder;
  bool on;
  String? language;
  String locale;
  final windowShot = GlobalKey(debugLabel: 'window');
  final navigator = GlobalKey<NavigatorState>();
  final messenger = GlobalKey<ScaffoldMessengerState>();
  late final shots = F12Screenshots(
    windowShot: windowShot,
    navigator: navigator,
    messenger: messenger,
    appName: 'Maprisma Test',
    filePrefix: 'maprisma-test',
    folder: () => folder,
    enabled: () => on,
    language: language == null ? null : () => language!,
  );

  Widget app({bool boundary = true}) => MaterialApp(
    navigatorKey: navigator,
    scaffoldMessengerKey: messenger,
    locale: Locale(locale),
    supportedLocales: const [Locale('en'), Locale('de')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    builder: (context, child) => boundary ? RepaintBoundary(key: windowShot, child: child!) : child!,
    home: const Scaffold(body: Center(child: Text('window content'))),
  );
}

/// Lets toImage/toByteData (real async work) finish until [done] is on screen.
Future<void> _until(WidgetTester tester, Finder done) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 100 && done.evaluate().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      tester.binding.scheduleFrame();
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
}

List<String> _files(String dir, String ending) =>
    Directory(dir).existsSync() ? [for (final f in Directory(dir).listSync()) if (f.path.endsWith(ending)) f.path] : [];

void main() {
  late TempHome home;
  setUp(() => home = TempHome());
  tearDown(() => home.dispose());

  testWidgets('F12 saves the window and the note (Done)', (tester) async {
    final s = _Shot('${home.path}/shots');
    await tester.pumpWidget(s.app());
    s.shots.attach();
    addTearDown(s.shots.detach);
    await tester.sendKeyEvent(LogicalKeyboardKey.f12);
    await _until(tester, find.text('Screenshot saved'));
    expect(find.text('Screenshot saved'), findsOneWidget);
    expect(s.shots.shooting, isTrue);
    expect(find.textContaining('Saved as '), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('screenshot-note')), 'button too small');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(s.shots.shooting, isFalse);
    final png = _files(s.folder, '.png');
    expect(png, hasLength(1));
    expect(png.single.split('/').last, startsWith('maprisma-test-'));
    expect(File(png.single).readAsBytesSync().sublist(1, 4), 'PNG'.codeUnits);
    expect(File(_files(s.folder, '.txt').single).readAsStringSync(), contains('button too small'));
    expect(Directory(s.folder).statSync().mode & 0x1ff, 0x1c0);
  });

  testWidgets('Esc keeps the typed note (PopScope canPop: false), Enter too', (tester) async {
    final s = _Shot('${home.path}/shots');
    await tester.pumpWidget(s.app());
    unawaited(s.shots.take());
    await _until(tester, find.text('Screenshot saved'));
    await tester.enterText(find.byKey(const ValueKey('screenshot-note')), 'kept on Esc');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Screenshot saved'), findsNothing);
    expect(File(_files(s.folder, '.txt').single).readAsStringSync(), contains('kept on Esc'));

    unawaited(s.shots.take());
    await _until(tester, find.text('Screenshot saved'));
    await tester.enterText(find.byKey(const ValueKey('screenshot-note')), 'sent with Enter');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(_files(s.folder, '.png'), hasLength(2));
    expect(_files(s.folder, '.txt').map((f) => File(f).readAsStringSync()).join(), contains('sent with Enter'));
  });

  testWidgets('an empty note leaves no .txt', (tester) async {
    final s = _Shot('${home.path}/shots');
    await tester.pumpWidget(s.app());
    unawaited(s.shots.take());
    await _until(tester, find.text('Screenshot saved'));
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(_files(s.folder, '.png'), hasLength(1));
    expect(_files(s.folder, '.txt'), isEmpty);
  });

  testWidgets('switched off, with a modifier, other keys, or detached: F12 does nothing', (tester) async {
    final s = _Shot('${home.path}/shots', on: false);
    await tester.pumpWidget(s.app());
    s.shots.attach();
    expect(s.shots.handleKey(const KeyDownEvent(physicalKey: PhysicalKeyboardKey.f12, logicalKey: LogicalKeyboardKey.f12, timeStamp: Duration.zero)), isFalse);
    s.on = true;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f12);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f11);
    s.shots.detach();
    await tester.sendKeyEvent(LogicalKeyboardKey.f12);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.text('Screenshot saved'), findsNothing);
    expect(_files(s.folder, '.png'), isEmpty);
    expect(s.shots.handleKey(const KeyUpEvent(physicalKey: PhysicalKeyboardKey.f12, logicalKey: LogicalKeyboardKey.f12, timeStamp: Duration.zero)), isFalse);
  });

  testWidgets('one shot at a time', (tester) async {
    final s = _Shot('${home.path}/shots');
    await tester.pumpWidget(s.app());
    unawaited(s.shots.take());
    unawaited(s.shots.take());
    await _until(tester, find.text('Screenshot saved'));
    unawaited(s.shots.take()); // dialog open: still busy
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(_files(s.folder, '.png'), hasLength(1));
    expect(find.text('Screenshot saved'), findsNothing);
  });

  testWidgets('nothing drawn: a snack bar without "Bad state", in the app language', (tester) async {
    final s = _Shot('${home.path}/shots', language: 'de');
    await tester.pumpWidget(s.app(boundary: false));
    await s.shots.take();
    await tester.pump();
    expect(
      find.text('Das Bildschirmfoto konnte nicht gespeichert werden: Das Fenster hat nichts gezeichnet.'),
      findsOneWidget,
    );
    expect(s.shots.shooting, isFalse);
  });

  testWidgets('a folder that cannot be made: the OS reason in the snack bar', (tester) async {
    File('${home.path}/blocker').writeAsStringSync('x');
    final s = _Shot('${home.path}/blocker/shots');
    await tester.pumpWidget(s.app());
    await tester.runAsync(() => s.shots.take());
    await tester.pump();
    expect(find.textContaining('The screenshot could not be saved: '), findsOneWidget);
    expect(find.textContaining('Bad state'), findsNothing);
  });

  testWidgets('the dialog follows the app locale (German) when no language is given', (tester) async {
    final s = _Shot('${home.path}/shots', locale: 'de');
    await tester.pumpWidget(s.app());
    unawaited(s.shots.take());
    await _until(tester, find.text('Bildschirmfoto gespeichert'));
    expect(find.text('Fertig'), findsOneWidget);
    expect(find.textContaining('Gespeichert als '), findsOneWidget);
    await tester.tap(find.text('Fertig'));
    await tester.pumpAndSettle();
  });

  test('ScreenshotStrings: 8 languages, all 7 texts, same placeholders', () {
    expect(screenshotCatalog.keys.toSet(), {'en', 'de', 'fr', 'es', 'it', 'pt', 'nl', 'pl'});
    expect(screenshotTemplates, hasLength(7));
    final placeholder = RegExp(r'\{\d+\}');
    for (final MapEntry(key: lang, value: texts) in screenshotCatalog.entries) {
      if (lang == 'en') {
        expect(texts, isEmpty);
        continue;
      }
      expect(texts.keys.toSet(), screenshotTemplates.toSet(), reason: lang);
      for (final t in screenshotTemplates) {
        expect(placeholder.allMatches(texts[t]!).map((m) => m[0]).toSet(), placeholder.allMatches(t).map((m) => m[0]).toSet());
      }
    }
    expect(const ScreenshotStrings('pt').tr('Done'), 'Concluído');
    expect(const ScreenshotStrings('pl_PL.UTF-8').trf('Saved as {0}', ['x']), 'Zapisano jako x');
    expect(const ScreenshotStrings('xx').tr('Done'), 'Done');
  });
}
