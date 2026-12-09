import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// What a [ProcessRunner] run gave: the exit code (or `null` when there is none: the program did
/// not start, ran into the timeout or wrote too much) and stdout / stderr, kept apart.
final class RunOutput {
  const RunOutput({
    this.exitCode,
    this.stdout = '',
    this.stderr = '',
    this.timedOut = false,
    this.truncated = false,
    this.startError,
  });

  /// `null` when the program could not start ([startError]), was stopped at the timeout
  /// ([timedOut]) or wrote more than allowed ([truncated]).
  final int? exitCode;
  final String stdout;
  final String stderr;

  /// Stopped (SIGKILL) at the timeout.
  final bool timedOut;

  /// Stopped (SIGKILL) because stdout or stderr went over the byte limit; the text up to the
  /// limit is kept.
  final bool truncated;

  /// Why the program did not start (usually a [ProcessException]); `null` when it started.
  final Object? startError;

  /// Exit code 0, and neither stopped nor cut off.
  bool get ok => exitCode == 0 && !timedOut && !truncated;

  @override
  String toString() =>
      'RunOutput(exitCode: $exitCode, timedOut: $timedOut, truncated: $truncated, startError: $startError, '
      'stdout: ${stdout.length} chars, stderr: ${stderr.length} chars)';
}

/// Runs a program (argv only, never through a shell). Production code uses
/// [BoundedProcessRunner]; tests inject `FakeProcessRunner` from `package:maprisma_core_kit/testing.dart`.
///
/// Never throws for a start failure, a timeout or too much output: those come back in
/// [RunOutput] with `exitCode == null` and a flag.
abstract interface class ProcessRunner {
  /// Runs [argv] (`argv.first` is the program). [timeout] bounds the whole run, [maxBytes]
  /// bounds stdout and stderr each. [stdin] is written as UTF-8 and then closed (without it
  /// stdin is closed at once). With [includeParentEnvironment] `false` the program sees only
  /// [environment].
  Future<RunOutput> run(
    List<String> argv, {
    Duration? timeout,
    int? maxBytes,
    String? stdin,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  });
}

/// The real [ProcessRunner]: `Process.start`, stdout and stderr read separately and bounded
/// ([maxBytes] each, default [defaultMaxBytes]), one deadline for the whole run ([timeout],
/// default [defaultTimeout]); the process is killed (SIGKILL) when a bound is hit.
final class BoundedProcessRunner implements ProcessRunner {
  const BoundedProcessRunner({
    this.defaultTimeout = const Duration(seconds: 10),
    this.defaultMaxBytes = 1024 * 1024,
  });

  final Duration defaultTimeout;
  final int defaultMaxBytes;

  @override
  Future<RunOutput> run(
    List<String> argv, {
    Duration? timeout,
    int? maxBytes,
    String? stdin,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    if (argv.isEmpty) {
      return RunOutput(startError: ArgumentError.value(argv, 'argv', 'no program'));
    }
    final limit = maxBytes ?? defaultMaxBytes;
    final deadline = timeout ?? defaultTimeout;
    final Process process;
    try {
      process = await Process.start(
        argv.first,
        argv.sublist(1),
        environment: environment,
        includeParentEnvironment: includeParentEnvironment,
      );
    } on Object catch (e) {
      return RunOutput(startError: e);
    }
    final clock = Stopwatch()..start();
    Duration left() {
      final rest = deadline - clock.elapsed;
      return rest.isNegative ? Duration.zero : rest;
    }

    // stdin: written and closed without waiting (a program that never reads must not block the
    // run); a broken pipe is no error of the run.
    unawaited(process.stdin.done.then<void>((_) {}, onError: (Object _) {}));
    try {
      if (stdin != null) process.stdin.add(utf8.encode(stdin));
      unawaited(process.stdin.close().then<void>((_) {}, onError: (Object _) {}));
    } on Object {
      // the process is already gone
    }

    var truncated = false;
    final out = _Capture(limit);
    final err = _Capture(limit);
    void overflow() {
      if (truncated) return;
      truncated = true;
      process.kill(ProcessSignal.sigkill);
    }

    final subs = [
      process.stdout.listen((chunk) {
        if (!out.add(chunk)) overflow();
      }, cancelOnError: true),
      process.stderr.listen((chunk) {
        if (!err.add(chunk)) overflow();
      }, cancelOnError: true),
    ];
    final streams = [
      for (final sub in subs) sub.asFuture<void>().then<void>((_) {}, onError: (Object _) {}),
    ];
    void stopReading() {
      for (final sub in subs) {
        sub.cancel().ignore();
      }
    }

    RunOutput result(int? code, {bool timedOut = false}) => RunOutput(
      exitCode: (timedOut || truncated) ? null : code,
      stdout: out.text,
      stderr: err.text,
      timedOut: timedOut,
      truncated: truncated,
    );

    int code;
    try {
      code = await process.exitCode.timeout(left());
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      stopReading();
      return result(null, timedOut: true);
    }
    // a child that keeps the pipes open after the program ended leaves no reader behind; after a
    // cut-off at most 1 s more, and never past the caller's deadline
    final rest = left();
    final drain = truncated && rest > const Duration(seconds: 1) ? const Duration(seconds: 1) : rest;
    await Future.wait(streams).timeout(drain, onTimeout: () {
      stopReading();
      return const [];
    });
    return result(code);
  }
}

final class _Capture {
  _Capture(this.limit);
  final int limit;
  final BytesBuilder _bytes = BytesBuilder(copy: false);

  /// Adds [chunk] up to [limit]; `false` when something had to be left out.
  bool add(List<int> chunk) {
    final room = limit - _bytes.length;
    if (chunk.length <= room) {
      _bytes.add(chunk);
      return true;
    }
    if (room > 0) _bytes.add(chunk.sublist(0, room));
    return false;
  }

  String get text => utf8.decode(_bytes.toBytes(), allowMalformed: true);
}
