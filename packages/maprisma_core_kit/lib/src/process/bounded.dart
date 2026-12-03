import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// Runs [command] (argv-only, never through a shell) and returns its stdout bytes,
/// capped at [maxBytes] and bounded by [timeout].
///
/// When [includeParentEnvironment] is `true` (default), entries in [environment]
/// overlay [Platform.environment] (preserving `PATH`, display variables, etc.).
/// Set [includeParentEnvironment] to `false` for a completely isolated environment.
///
/// Returns `null` if [command] is empty, fails to start, exits with a code outside
/// [okCodes] (an empty [okCodes] accepts any exit code), exceeds [maxBytes], or
/// exceeds [timeout]. Stderr is drained and discarded; the process is killed with
/// `SIGKILL` whenever a bound is hit.
Future<Uint8List?> readBoundedBytes(
  List<String> command, {
  int maxBytes = 64 * 1024,
  Duration timeout = const Duration(seconds: 1),
  Set<int> okCodes = const {0},
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
}) async {
  if (command.isEmpty) return null;
  Process process;
  try {
    process = await Process.start(
      command.first,
      command.sublist(1),
      environment: environment,
      includeParentEnvironment: includeParentEnvironment,
    );
  } on ProcessException {
    return null;
  }
  process.stdin.close().ignore();
  final err = process.stderr.drain<void>()..ignore();
  final out = BytesBuilder(copy: false);
  var tooMuch = false;
  final done = Completer<void>();
  late StreamSubscription<List<int>> sub;
  sub = process.stdout.listen(
    (chunk) {
      if (out.length + chunk.length > maxBytes) {
        tooMuch = true;
        process.kill(ProcessSignal.sigkill);
        sub.cancel();
        if (!done.isCompleted) done.complete();
        return;
      }
      out.add(chunk);
    },
    onDone: () {
      if (!done.isCompleted) done.complete();
    },
    onError: (_) {
      if (!done.isCompleted) done.complete();
    },
  );
  // one deadline for the whole run (not [timeout] per step)
  final clock = Stopwatch()..start();
  Duration left() {
    final rest = timeout - clock.elapsed;
    return rest.isNegative ? Duration.zero : rest;
  }

  try {
    await done.future.timeout(left());
    final code = await process.exitCode.timeout(left());
    await err.timeout(left(), onTimeout: () {});
    if (tooMuch || !(okCodes.contains(code) || okCodes.isEmpty)) return null;
    return out.takeBytes();
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    await sub.cancel();
    return null;
  }
}

/// Runs [command] (argv-only) and decodes bounded stdout as UTF-8, or returns `null`.
Future<String?> readBoundedText(
  List<String> command, {
  int maxBytes = 64 * 1024,
  Duration timeout = const Duration(seconds: 1),
  Set<int> okCodes = const {0},
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
}) async {
  final bytes = await readBoundedBytes(
    command,
    maxBytes: maxBytes,
    timeout: timeout,
    okCodes: okCodes,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
  );
  return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
}

/// Alias for [readBoundedText].
Future<String?> readBoundedOutput(
  List<String> command, {
  int maxBytes = 64 * 1024,
  Duration timeout = const Duration(seconds: 1),
  Set<int> okCodes = const {0},
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
}) => readBoundedText(
  command,
  maxBytes: maxBytes,
  timeout: timeout,
  okCodes: okCodes,
  environment: environment,
  includeParentEnvironment: includeParentEnvironment,
);

/// Runs [command] (argv-only) and captures `(exitCode, combinedStdoutAndStderr)`
/// under a single byte cap ([maxBytes]) and [timeout].
///
/// The exit code is `null` when the command could not start, exceeded [timeout],
/// exceeded [maxBytes], or was stopped by [stopWhen] (checked every 500 ms).
/// When [group] is `true` (e.g. a command wrapped in `setsid`), killing targets
/// the entire process group via `kill(-pid, SIGKILL)` on Linux so child processes
/// do not outlive it.
Future<(int?, String)> runBounded(
  List<String> command, {
  int maxBytes = 64 * 1024,
  Duration timeout = const Duration(seconds: 1),
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
  Future<bool> Function()? stopWhen,
  bool group = false,
}) async {
  if (command.isEmpty) return (null, '');
  Process process;
  try {
    process = await Process.start(
      command.first,
      command.sublist(1),
      environment: environment,
      includeParentEnvironment: includeParentEnvironment,
    );
  } on ProcessException {
    return (null, '');
  }
  process.stdin.close().ignore();
  void killAll() {
    if (!group || !_killProcessGroup(process.pid)) {
      process.kill(ProcessSignal.sigkill);
    }
  }

  final out = BytesBuilder(copy: false);
  var tooMuch = false;
  void take(List<int> chunk) {
    if (tooMuch) return;
    if (out.length + chunk.length > maxBytes) {
      tooMuch = true;
      killAll();
      return;
    }
    out.add(chunk);
  }

  final subs = [process.stdout.listen(take), process.stderr.listen(take)];
  final streams = [for (final sub in subs) sub.asFuture<void>()];
  var checking = false;
  final watch = stopWhen == null
      ? null
      : Timer.periodic(const Duration(milliseconds: 500), (_) async {
          if (tooMuch || checking) return;
          checking = true;
          try {
            if (await stopWhen()) {
              tooMuch = true;
              killAll();
            }
          } on Object {
            // a failing check stops nothing (never an unhandled error in the timer)
          } finally {
            checking = false;
          }
        });
  try {
    final code = await process.exitCode.timeout(timeout);
    watch?.cancel();
    if (group) _killProcessGroup(process.pid);
    await Future.wait(streams).timeout(
      tooMuch ? const Duration(seconds: 1) : timeout,
      onTimeout: () {
        // a child outside the group keeps the pipes open: no reader is left behind
        for (final sub in subs) {
          sub.cancel().ignore();
        }
        return const [];
      },
    );
    return (tooMuch ? null : code, utf8.decode(out.takeBytes(), allowMalformed: true));
  } on TimeoutException {
    watch?.cancel();
    killAll();
    // a child that keeps the pipes open (outside the group) leaves no reader behind
    for (final sub in subs) {
      sub.cancel().ignore();
    }
    return (null, utf8.decode(out.takeBytes(), allowMalformed: true));
  }
}

final int Function(int, int)? _linuxKill = Platform.isLinux
    ? DynamicLibrary.open('libc.so.6').lookupFunction<Int Function(Int, Int), int Function(int, int)>('kill')
    : null;

bool _killProcessGroup(int pid) {
  final kill = _linuxKill;
  // kill(0 or -1, …) would hit this app's own group or every process of the account
  if (kill == null || pid <= 1) return false;
  return kill(-pid, 9) == 0;
}
