import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/files.dart';

final class FakeVoice {
  FakeVoice._(this.dir);
  final Directory dir;

  static Future<FakeVoice> create({
    bool ready = true,
    bool enabled = true,
    String finalText = 'hello world',
    bool typed = false,
  }) async {
    final dir = await Directory.systemTemp.createTemp('kit-fake-voice-');
    final bin = Directory('${dir.path}/bin')..createSync();
    Directory('${dir.path}/home').createSync();
    final fake = FakeVoice._(dir);
    fake.status(ready: ready, enabled: enabled);
    fake.result(finalText, typed: typed);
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

  void result(String text, {bool typed = false}) {
    File('${dir.path}/final.txt').writeAsStringSync(text);
    File('${dir.path}/typed').writeAsStringSync(typed ? 'true' : 'false');
  }

  void hangStatus() {
    File('${dir.path}/hang-status').writeAsStringSync('1');
    VoiceInput.forget();
  }

  void deaf() => File('${dir.path}/deaf').writeAsStringSync('1');

  int? pid(String name) {
    final f = File('${dir.path}/$name');
    return f.existsSync() ? int.tryParse(f.readAsStringSync().trim()) : null;
  }

  static bool running(int pid) {
    final f = File('/proc/$pid/stat');
    if (!f.existsSync()) return false;
    try {
      final stat = f.readAsStringSync();
      return !stat.substring(stat.lastIndexOf(')') + 1).trimLeft().startsWith('Z');
    } on FileSystemException {
      return false;
    }
  }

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
