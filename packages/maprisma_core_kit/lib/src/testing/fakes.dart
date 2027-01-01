import 'dart:async';
import 'dart:io';

import '../clock/clock.dart';
import '../files/private_files.dart' show createPrivateTempDirectory;
import '../net/http.dart';
import '../process/runner.dart';

/// One request a [FakeFetcher] got.
typedef FakeFetch = ({String url, Map<String, String> headers, int maxBytes, String? etag});

/// A scripted [Fetcher]: answers per URL from [routes] (a [Reply], a [FetchError] or other error
/// to throw, or a function of the request giving either), else [fallback], else throws a
/// `FetchError('no route: <url>', status: 404)`. Records every request in [requests].
final class FakeFetcher implements Fetcher {
  FakeFetcher([Map<String, Object>? routes, this.fallback]) : routes = {...?routes};

  /// URL → [Reply] | error to throw | `FutureOr<Object> Function(FakeFetch request)`.
  final Map<String, Object> routes;
  Object? fallback;
  final requests = <FakeFetch>[];

  /// Answers [url] with a 200 reply of [body] from now on.
  void reply(String url, String body, {int status = 200, String? etag}) =>
      routes[url] = Reply(status, body, etag: etag);

  /// Lets [url] fail with [error] (default: a [FetchError]) from now on.
  void fail(String url, [Object? error]) => routes[url] = error ?? FetchError('failed: $url');

  @override
  Future<Reply> get(String url, {Map<String, String> headers = const {}, int maxBytes = 8 << 20, String? etag}) async {
    final request = (url: url, headers: Map<String, String>.unmodifiable(headers), maxBytes: maxBytes, etag: etag);
    requests.add(request);
    Object? answer = routes[url] ?? fallback;
    if (answer is FutureOr<Object> Function(FakeFetch)) answer = await answer(request);
    if (answer is Reply) return answer;
    if (answer == null) throw FetchError('no route: $url', status: 404);
    throw answer;
  }
}

/// One run a [FakeProcessRunner] got.
typedef FakeProcessCall = ({
  List<String> argv,
  Duration? timeout,
  int? maxBytes,
  String? stdin,
  Map<String, String>? environment,
  bool includeParentEnvironment,
});

/// A scripted [ProcessRunner]: nothing is started. Answers are looked up by the exact argv
/// ([on]), then by the program ([onProgram], `argv.first` or its last path segment), then
/// [fallback]; an unscripted program "is missing" (`startError` [ProcessException], errno 2).
/// Every run is recorded in [calls].
final class FakeProcessRunner implements ProcessRunner {
  FakeProcessRunner({this.fallback});

  /// Answer for anything not scripted (`null`: the program is missing).
  RunOutput? fallback;
  final calls = <FakeProcessCall>[];
  final _byArgv = <String, Object>{};
  final _byProgram = <String, Object>{};

  static String _key(List<String> argv) => argv.join('\x00');

  /// Answers exactly [argv] with [output] (a [RunOutput] or `FutureOr<RunOutput> Function(FakeProcessCall)`).
  void on(List<String> argv, Object output) => _byArgv[_key(argv)] = _checked(output);

  /// Answers every run of [program] (any arguments) with [output] (as for [on]).
  void onProgram(String program, Object output) => _byProgram[program] = _checked(output);

  /// Shorthand: [program] prints [stdout] and exits with [exitCode].
  void prints(String program, String stdout, {int exitCode = 0, String stderr = ''}) =>
      onProgram(program, RunOutput(exitCode: exitCode, stdout: stdout, stderr: stderr));

  static Object _checked(Object output) {
    if (output is RunOutput || output is FutureOr<RunOutput> Function(FakeProcessCall)) return output;
    throw ArgumentError.value(output, 'output', 'a RunOutput or a FutureOr<RunOutput> Function(FakeProcessCall)');
  }

  /// The argv of every run so far.
  List<List<String>> get argvs => [for (final c in calls) c.argv];

  @override
  Future<RunOutput> run(
    List<String> argv, {
    Duration? timeout,
    int? maxBytes,
    String? stdin,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    final call = (
      argv: List<String>.unmodifiable(argv),
      timeout: timeout,
      maxBytes: maxBytes,
      stdin: stdin,
      environment: environment == null ? null : Map<String, String>.unmodifiable(environment),
      includeParentEnvironment: includeParentEnvironment,
    );
    calls.add(call);
    if (argv.isEmpty) return RunOutput(startError: ArgumentError.value(argv, 'argv', 'no program'));
    final program = argv.first;
    final answer =
        _byArgv[_key(argv)] ?? _byProgram[program] ?? _byProgram[program.split('/').last] ?? fallback;
    return switch (answer) {
      final RunOutput out => out,
      final FutureOr<RunOutput> Function(FakeProcessCall) make => await make(call),
      _ => RunOutput(startError: ProcessException(program, argv.sublist(1), 'No such file or directory', 2)),
    };
  }
}

/// A [Clock] that stands still until moved: pass [clock] (or [now]) where a `Clock` is wanted.
final class FixedClock {
  FixedClock([DateTime? start]) : current = start ?? DateTime.utc(2026, 1, 1, 12);

  DateTime current;

  /// The current fixed time.
  DateTime now() => current;

  /// This clock as a [Clock].
  Clock get clock => now;

  /// Moves the clock on by [by].
  void advance(Duration by) => current = current.add(by);

  /// Sets the clock to [to].
  void set(DateTime to) => current = to;
}

/// A private (0700) temporary home with `.config`, `.local/state`, `.local/share` and `.cache`;
/// [environment] points `HOME` and the four `XDG_*_HOME` variables at it (plus [extra]).
/// [dispose] removes it.
final class TempHome {
  TempHome._(this.dir, this.environment);

  factory TempHome({String prefix = 'maprisma-home-', Map<String, String> extra = const {}}) {
    final dir = createPrivateTempDirectory(prefix: prefix);
    final home = dir.path;
    final env = <String, String>{
      'HOME': home,
      if (Platform.isWindows) 'USERPROFILE': home,
      'XDG_CONFIG_HOME': '$home/.config',
      'XDG_STATE_HOME': '$home/.local/state',
      'XDG_DATA_HOME': '$home/.local/share',
      'XDG_CACHE_HOME': '$home/.cache',
      ...extra,
    };
    for (final key in const ['XDG_CONFIG_HOME', 'XDG_STATE_HOME', 'XDG_DATA_HOME', 'XDG_CACHE_HOME']) {
      Directory(env[key]!).createSync(recursive: true);
    }
    return TempHome._(dir, Map.unmodifiable(env));
  }

  final Directory dir;
  final Map<String, String> environment;

  String get path => dir.path;
  String get config => environment['XDG_CONFIG_HOME']!;
  String get state => environment['XDG_STATE_HOME']!;
  String get data => environment['XDG_DATA_HOME']!;
  String get cache => environment['XDG_CACHE_HOME']!;

  void dispose() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}
