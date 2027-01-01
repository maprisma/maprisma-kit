import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_ui/errors.dart';

void main() {
  late TempHome home;
  setUp(() => home = TempHome());
  tearDown(() => home.dispose());

  String logText(String appId) => File('${home.state}/$appId/errors.log').readAsStringSync();

  test('FlutterError.onError: logged, then handed to the previous handler', () {
    final testHandler = FlutterError.onError;
    final presented = <FlutterErrorDetails>[];
    FlutterError.onError = presented.add;
    final handlers = installMaprismaErrorHandlers(appId: 'demo', environment: home.environment);
    try {
      expect(MaprismaErrorHandlers.current, same(handlers));
      expect(Directory(handlers.log.folder).uri, Directory('${home.state}/demo').uri);
      final details = FlutterErrorDetails(
        exception: StateError('layout broke'),
        stack: StackTrace.fromString('#0 build (file:///w.dart:3:4)'),
        library: 'rendering library',
        context: ErrorDescription('during layout'),
      );
      FlutterError.onError!(details);
      expect(presented.single, same(details));
      final text = logText('demo');
      expect(text, contains('StateError: Bad state: layout broke'));
      expect(text, contains('context: rendering library: during layout'));
      expect(text, contains('#0 build (file:///w.dart:3:4)'));
      if (!Platform.isWindows) expect(File('${home.state}/demo/errors.log').statSync().mode & 0x1ff, 0x180);
    } finally {
      handlers.uninstall();
      expect(FlutterError.onError, equals(presented.add)); // the previous handler is back
      FlutterError.onError = testHandler;
    }
  });

  test('PlatformDispatcher.onError: logged, previous called, handled (true); uninstall restores', () {
    final testFlutter = FlutterError.onError;
    final before = PlatformDispatcher.instance.onError;
    final previous = <Object>[];
    bool prior(Object e, StackTrace s) {
      previous.add(e);
      return false;
    }

    PlatformDispatcher.instance.onError = prior;
    final handlers = installMaprismaErrorHandlers(appId: 'demo', environment: home.environment);
    final printed = <String?>[];
    final savedPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add(message);
    try {
      final handled = PlatformDispatcher.instance.onError!(
        const SocketException('async failure'),
        StackTrace.fromString('#0 later (file:///x.dart:9:9)'),
      );
      expect(handled, isTrue);
      expect(previous.single, isA<SocketException>());
      expect(logText('demo'), contains('SocketException: SocketException: async failure'));
      expect(logText('demo'), contains('#0 later (file:///x.dart:9:9)'));
      // tests run in debug mode: the error and its stack are printed too
      expect(kDebugMode, isTrue);
      expect(printed.join('\n'), contains('async failure'));
      expect(printed.join('\n'), contains('#0 later'));
    } finally {
      debugPrint = savedPrint;
      handlers.uninstall();
    }
    expect(PlatformDispatcher.instance.onError, same(prior));
    expect(FlutterError.onError, same(testFlutter));
    expect(MaprismaErrorHandlers.current, isNull);
    handlers.uninstall(); // twice is fine
    PlatformDispatcher.instance.onError = before;
  });

  test('a second install replaces the first; no previous handler is fine', () {
    final testFlutter = FlutterError.onError;
    final before = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = null;
    final first = installMaprismaErrorHandlers(appId: 'one', environment: home.environment);
    final second = installMaprismaErrorHandlers(appId: 'two', environment: home.environment);
    final savedPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    try {
      expect(MaprismaErrorHandlers.current, same(second));
      expect(PlatformDispatcher.instance.onError!(StateError('x'), StackTrace.empty), isTrue);
      expect(File('${home.state}/one/errors.log').existsSync(), isFalse);
      expect(logText('two'), contains('Bad state: x'));
      first.uninstall(); // already replaced: changes nothing
      expect(MaprismaErrorHandlers.current, same(second));
    } finally {
      debugPrint = savedPrint;
      second.uninstall();
    }
    expect(PlatformDispatcher.instance.onError, isNull);
    expect(FlutterError.onError, same(testFlutter));
    PlatformDispatcher.instance.onError = before;
  });

  test('an unusable log never breaks the handlers', () {
    final testFlutter = FlutterError.onError;
    final presented = <FlutterErrorDetails>[];
    FlutterError.onError = presented.add;
    // the state folder is a file: nothing can be written
    File('${home.state}/blocked').writeAsStringSync('x');
    final handlers = installMaprismaErrorHandlers(appId: 'blocked', environment: home.environment);
    try {
      FlutterError.onError!(FlutterErrorDetails(exception: StateError('still shown')));
      expect(presented, hasLength(1));
    } finally {
      handlers.uninstall();
      FlutterError.onError = testFlutter;
    }
  });
}
