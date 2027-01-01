import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/ai.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:test/test.dart';

void main() {
  group('parseVoiceEvent', () {
    test('parses every event kind and ignores junk/overlong lines', () {
      expect((parseVoiceEvent('{"event":"started","session":"a1"}') as VoiceStarted).session, 'a1');
      expect((parseVoiceEvent('{"event":"state","state":"listening"}') as VoiceStateEvent).state, 'listening');
      expect((parseVoiceEvent('{"event":"level","rms":7}') as VoiceLevel).rms, 1.0);
      expect((parseVoiceEvent('{"event":"partial","text":"hal"}') as VoicePartial).text, 'hal');
      final f = parseVoiceEvent('{"event":"final","text":"Hallo","typed":false,"engine":"whisper"}') as VoiceFinal;
      expect((f.text, f.typed, f.engine), ('Hallo', false, 'whisper'));
      expect((parseVoiceEvent('{"event":"error","code":"start","message":"Off"}') as VoiceError).code, 'start');
      expect((parseVoiceEvent('{"event":"closed","reason":"no_speech"}') as VoiceClosed).reason, 'no_speech');

      for (final line in ['', 'x', '[]', '{"event":"what"}', '{"event":"level","rms":"a"}']) {
        expect(parseVoiceEvent(line), isNull, reason: line);
      }
      expect(parseVoiceEvent('{"event":"partial","text":"${'a' * (voiceMaxLine + 1)}"}'), isNull);
    });

    test('VoiceStatus.parse handles ready, disabled, and invalid payloads', () {
      final s = VoiceStatus.parse('{"enabled":true,"ready":false,"why_not":"no_model","message":"No model"}');
      expect((s.installed, s.enabled, s.ready, s.usable, s.whyNot), (true, true, false, false, 'no_model'));
      expect(
        (s.noiseFilter, s.vadSensitivity, s.hallucinationFilter, s.mediaDuringDictation),
        ('standard', 'normal', true, 'keep'),
      );
      expect(VoiceStatus.parse('{"enabled":true,"ready":true}').usable, isTrue);
      expect(VoiceStatus.parse('nope').installed, isFalse);
      expect(
        (
          VoiceStatus.missing.noiseFilter,
          VoiceStatus.missing.vadSensitivity,
          VoiceStatus.missing.hallucinationFilter,
          VoiceStatus.missing.mediaDuringDictation,
        ),
        ('standard', 'normal', true, 'keep'),
      );
    });

    test('VoiceStatus.parse reads audio/dictation preference fields and falls back cleanly', () {
      final explicit = VoiceStatus.parse(
        '{"enabled":true,"ready":true,"noise_filter":"strong","vad_sensitivity":"sensitive",'
        '"hallucination_filter":false,"media_during_dictation":"pause"}',
      );
      expect(explicit.usable, isTrue);
      expect(explicit.noiseFilter, 'strong');
      expect(explicit.vadSensitivity, 'sensitive');
      expect(explicit.hallucinationFilter, isFalse);
      expect(explicit.mediaDuringDictation, 'pause');

      final invalidTypes = VoiceStatus.parse(
        '{"enabled":true,"ready":true,"noise_filter":42,"vad_sensitivity":"",'
        '"hallucination_filter":"no","media_during_dictation":null}',
      );
      expect(invalidTypes.noiseFilter, 'standard');
      expect(invalidTypes.vadSensitivity, 'normal');
      expect(invalidTypes.hallucinationFilter, isTrue);
      expect(invalidTypes.mediaDuringDictation, 'keep');
    });
  });

  test('VoiceLineSplitter strips CR, drops overlong lines, keeps split UTF-8', () async {
    final bytes = utf8.encode('a\r\n${'x' * 50}\nü\nend');
    final chunks = [bytes.sublist(0, 4), bytes.sublist(4, 55), bytes.sublist(55)];
    final lines = await Stream<List<int>>.fromIterable(chunks).transform(const VoiceLineSplitter(maxLine: 20)).toList();
    expect(lines, ['a', 'ü', 'end']);
  });

  group('with fake maprisma-voice', () {
    late FakeVoice fake;
    setUp(() async => fake = await FakeVoice.create());
    tearDown(() => fake.dispose());

    Future<List<VoiceEvent>> until(VoiceSession s, bool Function(VoiceEvent) when, void Function() then) async {
      final seen = <VoiceEvent>[];
      final done = Completer<void>();
      var acted = false;
      s.events.listen((e) {
        seen.add(e);
        if (!acted && when(e)) {
          acted = true;
          then();
        }
      }, onDone: done.complete);
      await done.future.timeout(const Duration(seconds: 10));
      return seen;
    }

    test('executable prefers ~/.local/bin over PATH', () async {
      final name = Platform.isWindows ? 'maprisma-voice.exe' : 'maprisma-voice';
      final fromPath = File('${fake.dir.path}/bin/$name');
      if (Platform.isWindows) {
        VoiceInput.environment!['PATH'] = ';.;"${fromPath.parent.path}";';
      }
      expect(FileSystemEntity.identicalSync(VoiceInput.executable()!, fromPath.path), isTrue);
      final local = Directory('${fake.dir.path}/home/.local/bin')..createSync(recursive: true);
      final preferred = fromPath.copySync('${local.path}/$name');
      chmodPath(preferred.path, 0x1ed);
      expect(FileSystemEntity.identicalSync(VoiceInput.executable()!, preferred.path), isTrue);
    });

    test('immediate dispose after cancel drains the pending command before closing stdin', () async {
      final s = await VoiceInput.start(appId: 'com.maprisma.Test');
      final seen = await until(s, (e) => e is VoicePartial, () {
        s.cancel();
        s.dispose();
      });
      expect((seen.last as VoiceClosed).reason, 'cancelled');
      await s.exitCode.timeout(const Duration(seconds: 5));
      expect(fake.stdinLines, ['cancel']);
    });

    test('finish flow returns final text and exits 0', () async {
      final s = await VoiceInput.start(appId: 'com.maprisma.Test', language: 'de');
      final seen = await until(s, (e) => e is VoicePartial, s.finish);
      expect(seen.whereType<VoiceFinal>().single.text, 'hello world');
      expect((seen.last as VoiceClosed).reason, 'finished');
      expect(await s.exitCode, 0);
      expect(fake.args.last, 'dictate --events --release --app-id com.maprisma.Test --language de');
    });

    test('cancel and dispose terminate session cleanly', () async {
      final s1 = await VoiceInput.start(appId: 'com.maprisma.Test', release: false);
      final seen1 = await until(s1, (e) => e is VoiceStateEvent && e.state == 'listening', s1.cancel);
      expect((seen1.last as VoiceClosed).reason, 'cancelled');
      await s1.exitCode.timeout(const Duration(seconds: 5));

      final s2 = await VoiceInput.start(appId: 'com.maprisma.Test');
      final seen2 = await until(s2, (e) => e is VoicePartial, s2.dispose);
      expect((seen2.last as VoiceClosed).reason, 'cancelled');
      await s2.exitCode.timeout(const Duration(seconds: 5));
    });

    test('hanging status is killed and reaped', () async {
      fake.hangStatus();
      final old = VoiceInput.statusTimeout;
      VoiceInput.statusTimeout = const Duration(milliseconds: 250);
      addTearDown(() => VoiceInput.statusTimeout = old);
      expect((await VoiceInput.available()).installed, isFalse);
      final pid = fake.pid('status.pid');
      expect(pid, isNotNull);
      expect(FakeVoice.running(pid!), isFalse);
    });
  });

  test('VoiceInput.formatMessage localizes user-facing error messages', () {
    VoiceInput.environment = {'HOME': '/nonexistent', 'PATH': '/nonexistent'};
    VoiceInput.formatMessage = (tpl, _) => 'LOC:$tpl';
    addTearDown(() {
      VoiceInput.environment = null;
      VoiceInput.formatMessage = null;
    });
    expect(
      () => VoiceInput.start(appId: 'com.maprisma.Test'),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'LOC:maprisma-voice is not installed')),
    );
  });
}
