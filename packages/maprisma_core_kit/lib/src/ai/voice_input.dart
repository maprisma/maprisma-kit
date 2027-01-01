// Maprisma Dictation: plain-Dart client for the shared voice service `maprisma-voice`.
//
// Runs `maprisma-voice dictate --events` with an argv list (never a shell) and parses
// its JSON lines into typed events. stdin remains open while a session runs: if this
// app exits, the closed pipe cancels the session so no microphone stays active.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../clock/clock.dart';

/// Parsed response of `maprisma-voice status --json`.
final class VoiceStatus {
  const VoiceStatus({
    required this.installed,
    this.enabled = false,
    this.ready = false,
    this.whyNot = '',
    this.message = '',
    this.engine = '',
    this.typedByEngine = false,
    this.noiseFilter = 'standard',
    this.vadSensitivity = 'normal',
    this.hallucinationFilter = true,
    this.mediaDuringDictation = 'keep',
  });

  /// Program absent or did not answer: mic buttons stay hidden.
  static const missing = VoiceStatus(installed: false);

  final bool installed;
  final bool enabled;
  final bool ready;

  /// Machine code (`disabled`, `no_model`, ...) and localized human message from the service.
  final String whyNot;
  final String message;
  final String engine;

  /// Whether an external engine types the text directly instead of returning it via stdout.
  final bool typedByEngine;

  /// Active audio / dictation settings reported by `maprisma-voice status --json`.
  final String noiseFilter;
  final String vadSensitivity;
  final bool hallucinationFilter;
  final String mediaDuringDictation;

  /// Mic buttons show only when the service is installed, enabled, and ready.
  bool get usable => installed && enabled && ready;

  /// Parses `status --json`; malformed or non-object payloads return [missing].
  static VoiceStatus parse(String json) {
    try {
      final m = jsonDecode(json.trim());
      if (m is! Map) return missing;
      String strOr(Object? v, String fallback) => v is String && v.isNotEmpty ? v : fallback;
      return VoiceStatus(
        installed: true,
        enabled: m['enabled'] == true,
        ready: m['ready'] == true,
        whyNot: m['why_not'] is String ? m['why_not'] as String : '',
        message: m['message'] is String ? m['message'] as String : '',
        engine: m['engine'] is String ? m['engine'] as String : '',
        typedByEngine: m['typed_by_engine'] == true,
        noiseFilter: strOr(m['noise_filter'], 'standard'),
        vadSensitivity: strOr(m['vad_sensitivity'], 'normal'),
        hallucinationFilter: m['hallucination_filter'] is bool ? m['hallucination_filter'] as bool : true,
        mediaDuringDictation: strOr(m['media_during_dictation'], 'keep'),
      );
    } on FormatException {
      return missing;
    }
  }
}

/// One event line from `maprisma-voice dictate --events`.
sealed class VoiceEvent {
  const VoiceEvent();
}

final class VoiceStarted extends VoiceEvent {
  const VoiceStarted(this.session);
  final String session;
}

/// `listening`, `transcribing`, `done`, `cancelled`, or `error`.
final class VoiceStateEvent extends VoiceEvent {
  const VoiceStateEvent(this.state);
  final String state;
}

/// Microphone RMS level in `[0.0, 1.0]`, emitted roughly 20 times/second while listening.
final class VoiceLevel extends VoiceEvent {
  const VoiceLevel(this.rms);
  final double rms;
}

/// Partial transcript recognized so far (local Whisper).
final class VoicePartial extends VoiceEvent {
  const VoicePartial(this.text);
  final String text;
}

/// Final dictation result; when [typed] is `true`, an external engine already typed the text.
final class VoiceFinal extends VoiceEvent {
  const VoiceFinal(this.text, {this.typed = false, this.engine = ''});
  final String text;
  final bool typed;
  final String engine;
}

final class VoiceError extends VoiceEvent {
  const VoiceError(this.code, this.message);
  final String code;
  final String message;
}

/// Terminal event (`finished`, `silence`, `no_speech`, `cancelled`, `preempted`, `error`, or `exited`).
final class VoiceClosed extends VoiceEvent {
  const VoiceClosed(this.reason);
  final String reason;
}

/// Lines exceeding this length are dropped to bound memory.
const voiceMaxLine = 64 * 1024;

String _str(Object? v) => v is String ? v : '';

/// Parses one JSON event line; returns `null` for unknown or invalid lines.
VoiceEvent? parseVoiceEvent(String line) {
  if (line.length > voiceMaxLine) return null;
  Object? m;
  try {
    m = jsonDecode(line);
  } on FormatException {
    return null;
  }
  if (m is! Map) return null;
  switch (m['event']) {
    case 'started':
      return VoiceStarted(_str(m['session']));
    case 'state':
      final s = _str(m['state']);
      return s.isEmpty ? null : VoiceStateEvent(s);
    case 'level':
      final r = m['rms'];
      if (r is! num || r.isNaN) return null;
      return VoiceLevel(r.toDouble().clamp(0.0, 1.0));
    case 'partial':
      return VoicePartial(_str(m['text']));
    case 'final':
      return VoiceFinal(_str(m['text']), typed: m['typed'] == true, engine: _str(m['engine']));
    case 'error':
      return VoiceError(_str(m['code']), _str(m['message']));
    case 'closed':
      return VoiceClosed(_str(m['reason']).isEmpty ? 'exited' : _str(m['reason']));
  }
  return null;
}

/// Splits a byte stream into UTF-8 lines, silently dropping lines longer than [maxLine].
final class VoiceLineSplitter extends StreamTransformerBase<List<int>, String> {
  const VoiceLineSplitter({this.maxLine = voiceMaxLine});
  final int maxLine;

  @override
  Stream<String> bind(Stream<List<int>> stream) async* {
    final buffer = <int>[];
    var skipping = false;
    await for (final chunk in stream) {
      for (final b in chunk) {
        if (b == 10) {
          if (!skipping) {
            var line = utf8.decode(buffer, allowMalformed: true);
            if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
            yield line;
          }
          buffer.clear();
          skipping = false;
        } else if (!skipping) {
          buffer.add(b);
          if (buffer.length > maxLine) {
            buffer.clear();
            skipping = true;
          }
        }
      }
    }
    if (!skipping && buffer.isNotEmpty) yield utf8.decode(buffer, allowMalformed: true);
  }
}

/// Formats a user-facing dictation error message template containing `{0}` placeholders.
typedef VoiceMessageFormatter = String Function(String template, List<Object?> values);

String _defaultVoiceFormat(String template, List<Object?> values) =>
    template.replaceAllMapped(RegExp(r'\{(\d+)\}'), (m) {
      final index = int.parse(m[1]!);
      return index < values.length ? '${values[index]}' : m[0]!;
    });

/// Discovery and session entry point for `maprisma-voice`.
abstract final class VoiceInput {
  /// Optional translator/formatter for user-facing error messages (`'The voice service did not answer.'`,
  /// `'maprisma-voice ended ({0}).'`, `'maprisma-voice is not installed'`).
  static VoiceMessageFormatter? formatMessage;

  static String _msg(String template, [List<Object?> values = const []]) =>
      (formatMessage ?? _defaultVoiceFormat)(template, values);

  /// Test environment override (`HOME`, `PATH`). Under `FLUTTER_TEST=true`, the real
  /// system binary is never invoked unless this is explicitly set.
  static Map<String, String>? environment;

  static Duration cacheFor = const Duration(seconds: 5);

  /// The clock the status cache ages by ([cacheFor]); tests set a fixed one.
  static Clock clock = systemClock;
  static Duration statusTimeout = const Duration(seconds: 8);
  static Duration startTimeout = const Duration(seconds: 15);
  static Duration finishTimeout = const Duration(seconds: 90);
  static Duration cancelTimeout = const Duration(seconds: 5);
  static Duration grace = const Duration(seconds: 2);
  static const statusMaxBytes = 64 * 1024;

  /// Tests only: delay before spawning `maprisma-voice` in [start].
  static Duration startDelay = Duration.zero;

  static VoiceStatus? _cached;
  static DateTime? _cachedAt;
  static Future<VoiceStatus>? _asking;

  static Map<String, String> get _env => environment ?? Platform.environment;

  /// Locates `~/.local/bin/maprisma-voice`, else the first executable on `PATH`; `null` if absent.
  static String? executable() {
    if (environment == null && Platform.environment['FLUTTER_TEST'] == 'true') return null;
    final env = _env;
    if (Platform.isWindows) {
      final profile = env['USERPROFILE'] ?? env['HOME'] ?? '';
      final dirs = [
        if (profile.isNotEmpty) p.join(profile, '.local', 'bin'),
        ...(env['PATH'] ?? '').split(';'),
      ];
      for (final raw in dirs) {
        final entry = raw.trim();
        final dir = entry.length >= 2 && entry.startsWith('"') && entry.endsWith('"')
            ? entry.substring(1, entry.length - 1)
            : entry;
        if (!p.isAbsolute(dir)) continue;
        final path = p.join(dir, 'maprisma-voice.exe');
        if (File(path).existsSync()) return path;
      }
      return null;
    }
    final home = env['HOME'] ?? '';
    final candidates = <String>[
      if (home.isNotEmpty) '$home/.local/bin/maprisma-voice',
      for (final dir in (env['PATH'] ?? '').split(':'))
        if (dir.isNotEmpty) '$dir/maprisma-voice',
    ];
    for (final path in candidates) {
      try {
        final stat = File(path).statSync();
        if (stat.type == FileSystemEntityType.file && stat.mode & 0x49 != 0) return path;
      } on FileSystemException {
        // try next
      }
    }
    return null;
  }

  /// Clears the cached [VoiceStatus].
  static void forget() {
    _cached = null;
    _cachedAt = null;
  }

  /// Queries `maprisma-voice status --json`, caching the result for [cacheFor] unless [fresh].
  static Future<VoiceStatus> available({bool fresh = false}) {
    final at = _cachedAt;
    if (!fresh && _cached != null && at != null && clock().difference(at) < cacheFor) {
      return Future.value(_cached);
    }
    return _asking ??= _ask().whenComplete(() => _asking = null);
  }

  /// The last cached [VoiceStatus], if any.
  static VoiceStatus? get cached => _cached;

  static Future<VoiceStatus> _ask() async {
    var status = VoiceStatus.missing;
    final exe = executable();
    if (exe != null) {
      try {
        final out = await _statusJson(exe);
        if (out != null) status = VoiceStatus.parse(out);
      } on Object {
        status = VoiceStatus.missing;
      }
    }
    _cached = status;
    _cachedAt = clock();
    return status;
  }

  static Future<String?> _statusJson(String exe) async {
    final p = await Process.start(exe, const ['status', '--json'], environment: environment);
    final out = <int>[];
    var tooMuch = false;
    final done = Completer<void>();
    p.stdin.close().catchError((_) {});
    p.stderr.listen((_) {}, onError: (_) {});
    p.stdout.listen(
      (b) {
        if (tooMuch) return;
        out.addAll(b);
        if (out.length > statusMaxBytes) {
          tooMuch = true;
          p.kill(ProcessSignal.sigkill); // at once: never wait out statusTimeout for an answer refused anyway
          if (!done.isCompleted) done.complete();
        }
      },
      onError: (_) {},
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    int? code;
    try {
      code = await p.exitCode.timeout(statusTimeout);
    } on TimeoutException {
      code = null;
    }
    if (code != null) await done.future.timeout(const Duration(seconds: 1), onTimeout: () {});
    if (code == null || tooMuch) {
      p.kill();
      try {
        await p.exitCode.timeout(const Duration(seconds: 1));
      } on TimeoutException {
        p.kill(ProcessSignal.sigkill);
        await p.exitCode.timeout(const Duration(seconds: 2), onTimeout: () => -1);
      }
      return null;
    }
    return code == 0 ? utf8.decode(out, allowMalformed: true) : null;
  }

  /// Starts a dictation session for [appId]. Throws [StateError] if `maprisma-voice` is not found.
  static Future<VoiceSession> start({required String appId, String? language, bool release = true}) async {
    final exe = executable();
    if (exe == null) throw StateError(_msg('maprisma-voice is not installed'));
    final args = <String>[
      'dictate',
      '--events',
      if (release) '--release',
      '--app-id',
      appId,
      if (language != null && language.isNotEmpty) ...['--language', language],
    ];
    if (startDelay > Duration.zero) await Future<void>.delayed(startDelay);
    final process = await Process.start(exe, args, environment: environment);
    return VoiceSession._(process);
  }
}

/// One active `maprisma-voice dictate --events` session.
final class VoiceSession {
  VoiceSession._(this._process) {
    _process.stderr.listen(
      (b) {
        _stderr.addAll(b);
        if (_stderr.length > 2048) _stderr.removeRange(0, _stderr.length - 2048);
      },
      onError: (_) {},
    );
    _process.stdout.transform(const VoiceLineSplitter()).listen(_line, onDone: _stdoutDone, onError: (_) {});
    _process.exitCode.then((code) {
      _exit = code;
      _exited.complete(code);
      if (_stdoutClosed) _end();
    });
    _watch = Timer(VoiceInput.startTimeout, () {
      if (!_started) _fail('timeout', VoiceInput._msg('The voice service did not answer.'));
    });
  }

  final Process _process;
  final _controller = StreamController<VoiceEvent>();
  final _stderr = <int>[];
  final _exited = Completer<int>();
  Timer? _watch;
  Timer? _kill;
  Timer? _cancelWatch;
  bool _started = false;
  bool _errored = false;
  bool _closed = false;
  bool _stdinClosed = false;
  Future<void> _pendingInput = Future<void>.value();
  bool _stdoutClosed = false;
  int? _exit;

  Stream<VoiceEvent> get events => _controller.stream;
  String session = '';
  bool get closed => _closed;
  Future<int> get exitCode => _exited.future;

  void _emit(VoiceEvent e) {
    if (_closed) return;
    if (e is VoiceStarted || e is VoiceError) _started = true;
    if (e is VoiceError) _errored = true;
    if (e is VoiceStarted) session = e.session;
    if (e is VoiceClosed) {
      _closed = true;
      _watch?.cancel();
      _cancelWatch?.cancel();
      _controller.add(e);
      _controller.close();
      dispose();
      return;
    }
    _controller.add(e);
  }

  void _line(String line) {
    final e = parseVoiceEvent(line);
    if (e != null) _emit(e);
  }

  void _stdoutDone() {
    _stdoutClosed = true;
    if (_exit != null) _end();
  }

  void _end() {
    _kill?.cancel();
    if (_closed) return;
    final why = utf8.decode(_stderr, allowMalformed: true).trim();
    if (_exit != 0 && !_errored) {
      _emit(
        VoiceError(
          'exited',
          why.isEmpty ? VoiceInput._msg('maprisma-voice ended ({0}).', [_exit]) : why.split('\n').last,
        ),
      );
    }
    _emit(const VoiceClosed('exited'));
  }

  void _fail(String code, String message) {
    _emit(VoiceError(code, message));
    _emit(const VoiceClosed('error'));
    dispose();
  }

  void _write(String line) {
    if (_stdinClosed) return;
    // A fast reply can close the session before the pipe has finished
    // flushing. Serialize writes and close so the sink is never bound twice.
    _pendingInput = _pendingInput.then<void>((_) async {
      _process.stdin.write(line);
      await _process.stdin.flush();
    }).catchError((_) {
      // The process may already be gone. exitCode handles cleanup.
    });
  }

  /// Stops listening and asks the service to transcribe.
  void finish() {
    _write('finish\n');
    _watch?.cancel();
    _watch = Timer(VoiceInput.finishTimeout, () {
      if (!_closed) _fail('timeout', VoiceInput._msg('The voice service did not answer.'));
    });
  }

  /// Cancels dictation without returning text, escalating if no `closed` event arrives within [VoiceInput.cancelTimeout].
  void cancel() {
    _write('cancel\n');
    if (_closed || _cancelWatch != null) return;
    _cancelWatch = Timer(VoiceInput.cancelTimeout, () {
      if (_closed) return;
      _emit(const VoiceClosed('cancelled'));
    });
  }

  void _closeStdin() {
    if (_stdinClosed) return;
    _stdinClosed = true;
    _pendingInput.then<void>((_) => _process.stdin.close()).ignore();
  }

  /// Closes stdin (cancelling any active session) and terminates the process after [VoiceInput.grace].
  void dispose() {
    _watch?.cancel();
    _closeStdin();
    if (_exit != null || _kill != null) return;
    _kill = Timer(VoiceInput.grace, () {
      if (_exit != null) return;
      _process.kill();
      _kill = Timer(const Duration(seconds: 1), () {
        if (_exit == null) _process.kill(ProcessSignal.sigkill);
      });
    });
  }
}
