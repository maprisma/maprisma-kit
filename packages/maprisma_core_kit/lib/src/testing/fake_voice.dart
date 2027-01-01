// A fake `maprisma-voice` on a temporary PATH for the voice tests (the kit's copy of the class the
// apps had in test/voice_fake.dart; the canonical script is maprisma/dictation clients/flutter/test). It answers `status --json` from status.json and plays
// a dictation: started, listening, a level, a partial; then reads stdin: `finish` → final text
// (final.txt) and closed finished; `cancel` or a closed stdin → cancelled. It records its
// arguments (args.log) and every stdin line (stdin.log). Nothing real is touched: HOME is a
// temporary folder too.

import 'dart:io';

import '../ai/voice_input.dart';
import '../files/private_files.dart' show chmodPath;

/// A fake `maprisma-voice` program for [VoiceInput] tests (pure Dart, no `WidgetTester`).
final class FakeVoice {
  FakeVoice._(this.dir);
  final Directory dir;

  static Future<FakeVoice> create({bool ready = true, bool enabled = true, String finalText = 'hello world', bool typed = false}) async {
    final dir = await Directory.systemTemp.createTemp('fake-voice-');
    final bin = Directory('${dir.path}/bin')..createSync();
    Directory('${dir.path}/home').createSync();
    final fake = FakeVoice._(dir);
    fake.status(ready: ready, enabled: enabled);
    fake.result(finalText, typed: typed);
    if (Platform.isWindows) {
      try {
        await _installWindowsVoice(bin);
        VoiceInput.environment = {
          'USERPROFILE': '${dir.path}/home',
          'HOME': '${dir.path}/home',
          'PATH': bin.path,
        };
        return fake;
      } catch (_) {
        await dir.delete(recursive: true);
        rethrow;
      }
    }
    final d = dir.path;
    final script = File('${bin.path}/maprisma-voice');
    script.writeAsStringSync('''#!/bin/sh
echo "\$@" >> "$d/args.log"
case "\$1" in
  status)
    if [ -f "$d/hang-status" ]; then echo \$\$ > "$d/status.pid"; exec sleep 30; fi
    cat "$d/status.json"; exit 0 ;;
  dictate) ;;
  *) exit 2 ;;
esac
if [ -f "$d/fail" ]; then
  echo '{"event":"error","code":"start","message":"No model"}'
  echo "Could not start: No model" >&2
  exit 1
fi
echo '{"event":"started","session":"s1"}'
echo 'not json'
echo '{"event":"state","state":"listening"}'
echo '{"event":"level","rms":0.4}'
echo '{"event":"partial","text":"hello"}'
if [ -f "$d/deaf" ]; then echo \$\$ > "$d/dictate.pid"; exec sleep 30; fi
while IFS= read -r line; do
  echo "\$line" >> "$d/stdin.log"
  case "\$line" in
    cancel)
      echo '{"event":"state","state":"cancelled"}'
      echo '{"event":"closed","reason":"cancelled"}'
      exit 1 ;;
    *)
      echo '{"event":"state","state":"transcribing"}'
      printf '{"event":"final","text":"%s","typed":%s,"engine":"whisper"}\\n' "\$(cat "$d/final.txt")" "\$(cat "$d/typed")"
      echo '{"event":"state","state":"done"}'
      echo '{"event":"closed","reason":"finished"}'
      exit 0 ;;
  esac
done
echo "EOF" >> "$d/stdin.log"
echo '{"event":"state","state":"cancelled"}'
echo '{"event":"closed","reason":"cancelled"}'
exit 1
''');
    chmodPath(script.path, 0x1ed); // 0755
    VoiceInput.environment = {'HOME': '${dir.path}/home', 'PATH': '${bin.path}:/usr/bin:/bin'};
    VoiceInput.forget();
    return fake;
  }

  void status({bool ready = true, bool enabled = true}) {
    File('${dir.path}/status.json').writeAsStringSync(
      '{"enabled":$enabled,"ready":$ready,"why_not":"${ready ? '' : 'no_model'}","message":"${ready ? 'Ready' : 'No model'}","engine":"whisper","typed_by_engine":false}\n',
    );
    VoiceInput.forget();
  }

  /// What the next dictation hears (sync: usable inside testWidgets).
  void result(String text, {bool typed = false}) {
    File('${dir.path}/final.txt').writeAsStringSync(text);
    File('${dir.path}/typed').writeAsStringSync(typed ? 'true' : 'false');
  }

  /// `status --json` never answers (it writes its pid to status.pid first).
  void hangStatus() {
    File('${dir.path}/hang-status').writeAsStringSync('1');
    VoiceInput.forget();
  }

  /// The next dictation never reads stdin and never ends by itself (pid in dictate.pid).
  void deaf() => File('${dir.path}/deaf').writeAsStringSync('1');

  /// The pid a hanging fake wrote, and whether that process still runs (not a zombie).
  int? pid(String name) {
    final f = File('${dir.path}/$name');
    return f.existsSync() ? int.tryParse(f.readAsStringSync().trim()) : null;
  }

  static bool running(int pid) {
    if (Platform.isWindows) {
      final result = Process.runSync('tasklist.exe', ['/fi', 'PID eq $pid', '/fo', 'csv', '/nh']);
      if (result.exitCode != 0) throw StateError('tasklist failed: ${result.stderr}');
      return result.stdout.toString().contains('","$pid","');
    }
    final f = File('/proc/$pid/stat');
    if (!f.existsSync()) return false;
    try {
      final stat = f.readAsStringSync();
      return !stat.substring(stat.lastIndexOf(')') + 1).trimLeft().startsWith('Z');
    } on FileSystemException {
      return false;
    }
  }

  /// The next dictation fails to start.
  void failStart() => File('${dir.path}/fail').writeAsStringSync('1');

  List<String> get args {
    final f = File('${dir.path}/args.log');
    return f.existsSync() ? f.readAsLinesSync() : const [];
  }

  List<String> get stdinLines {
    final f = File('${dir.path}/stdin.log');
    return f.existsSync() ? f.readAsLinesSync() : const [];
  }

  Future<void> dispose() async {
    VoiceInput.environment = null;
    VoiceInput.forget();
    await dir.delete(recursive: true);
  }
}

// Use an actual executable so status timeout and cancellation target the
// helper itself. Keep compiled bytes only for this test isolate.
Future<List<int>>? _compiledVoice;

Future<void> _installWindowsVoice(Directory bin) async {
  Future<List<int>> compile() async {
    final source = File('${bin.path}/voice.dart')..writeAsStringSync(_windowsVoice);
    final target = File('${bin.path}/voice.exe');
    final flutter = Platform.environment['FLUTTER_ROOT'];
    final dart = flutter == null ? Platform.resolvedExecutable : '$flutter/bin/cache/dart-sdk/bin/dart.exe';
    final result = await Process.run(dart, ['compile', 'exe', source.path, '-o', target.path]);
    if (result.exitCode != 0) throw StateError('Cannot build fake voice: ${result.stderr}');
    return target.readAsBytesSync();
  }

  final bytes = await (_compiledVoice ??= compile());
  File('${bin.path}/maprisma-voice.exe').writeAsBytesSync(bytes);
}

const _windowsVoice = r'''
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final dir = File(Platform.resolvedExecutable).parent.parent;
  File file(String name) => File('${dir.path}/$name');
  void log(String name, String value) => file(name).writeAsStringSync('$value\n', mode: FileMode.append);
  void hang(String name) {
    file('$name.pid').writeAsStringSync('$pid');
    sleep(const Duration(seconds: 30));
    exit(1);
  }
  log('args.log', args.join(' '));
  if (args.first == 'status') {
    if (file('hang-status').existsSync()) hang('status');
    stdout.write(file('status.json').readAsStringSync());
    return;
  }
  if (args.first != 'dictate') exit(2);
  if (file('fail').existsSync()) {
    print('{"event":"error","code":"start","message":"No model"}');
    stderr.writeln('Could not start: No model');
    exitCode = 1;
    return;
  }
  print('{"event":"started","session":"s1"}');
  print('not json');
  print('{"event":"state","state":"listening"}');
  print('{"event":"level","rms":0.4}');
  print('{"event":"partial","text":"hello"}');
  if (file('deaf').existsSync()) hang('dictate');
  final line = stdin.readLineSync();
  log('stdin.log', line ?? 'EOF');
  if (line == null || line == 'cancel') {
    print('{"event":"state","state":"cancelled"}');
    print('{"event":"closed","reason":"cancelled"}');
    exitCode = 1;
    return;
  }
  print('{"event":"state","state":"transcribing"}');
  print(jsonEncode({'event':'final','text':file('final.txt').readAsStringSync(),
    'typed':file('typed').readAsStringSync() == 'true','engine':'whisper'}));
  print('{"event":"state","state":"done"}');
  print('{"event":"closed","reason":"finished"}');
}
''';
