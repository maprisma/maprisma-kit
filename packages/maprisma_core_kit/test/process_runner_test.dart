import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart';
import 'package:maprisma_core_kit/process.dart';
import 'package:maprisma_core_kit/testing.dart';
import 'package:maprisma_core_kit/update.dart';
import 'package:test/test.dart';

import 'process_fixture.dart';

void main() {
  setUpProcessFixture();
  group('BoundedProcessRunner', () {
    const runner = BoundedProcessRunner();

    test('exit code, stdout and stderr kept apart', () async {
      final out = await runner.run(Platform.isWindows ? child('streams') : ['sh', '-c', 'echo out; echo err >&2; exit 3']);
      expect(out.exitCode, 3);
      expect(out.stdout, 'out\n');
      expect(out.stderr, 'err\n');
      expect(out.ok, isFalse);
      expect(out.timedOut, isFalse);
      expect(out.truncated, isFalse);
      expect(out.startError, isNull);
      final good = await runner.run(Platform.isWindows ? child('print', 'hi') : ['sh', '-c', 'printf hi']);
      expect(good.ok, isTrue);
      expect(good.stdout, 'hi');
    });

    test('stdin is written and closed; without it stdin is closed at once', () async {
      final fed = await runner.run(Platform.isWindows ? child('cat') : ['cat'], stdin: 'hello\nworld', timeout: const Duration(seconds: 5));
      expect(fed.exitCode, 0);
      expect(fed.stdout, 'hello\nworld');
      final empty = await runner.run(Platform.isWindows ? child('cat') : ['cat'], timeout: const Duration(seconds: 5));
      expect(empty.exitCode, 0);
      expect(empty.timedOut, isFalse);
      expect(empty.stdout, '');
    });

    test('a program that never reads a big stdin does not block the run', () async {
      final out = await runner.run(
        Platform.isWindows ? child('exit') : ['sh', '-c', 'exit 0'],
        stdin: 'x' * (4 * 1024 * 1024),
        timeout: const Duration(seconds: 5),
      );
      expect(out.exitCode, 0);
      expect(out.timedOut, isFalse);
    });

    test('timeout kills the program: exitCode null, timedOut, the process is gone', () async {
      final dir = await Directory.systemTemp.createTemp('kit-runner-');
      addTearDown(() => dir.delete(recursive: true));
      final clock = Stopwatch()..start();
      final out = await runner.run(
        Platform.isWindows ? child('sleep', '${dir.path}/pid') : ['sh', '-c', 'echo \$\$ > "\$1"; exec sleep 30', 'sh', '${dir.path}/pid'],
        timeout: const Duration(milliseconds: 400),
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      expect(out.exitCode, isNull);
      expect(out.timedOut, isTrue);
      expect(out.ok, isFalse);
      final pid = int.parse(File('${dir.path}/pid').readAsStringSync().trim());
      if (!Platform.isWindows) addTearDown(() => Process.killPid(pid, ProcessSignal.sigkill));
      var gone = false;
      for (var i = 0; i < 40 && !gone; i++) {
        gone = !FakeVoice.running(pid);
        if (!gone) await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(gone, isTrue, reason: 'sleep (pid $pid) still runs after the timeout');
    });

    test('after a cut-off, a child holding the pipes never keeps the run past the deadline', () async {
      final dir = await Directory.systemTemp.createTemp('kit-runner-');
      addTearDown(() => dir.delete(recursive: true));
      final clock = Stopwatch()..start();
      final out = await runner.run(
        Platform.isWindows ? child('inherit', '${dir.path}/pid', 'overflow') : ['sh', '-c', 'sleep 30 & echo \$! > "\$1"; yes', 'sh', '${dir.path}/pid'],
        timeout: const Duration(milliseconds: 200),
        maxBytes: 100,
      );
      final took = clock.elapsed;
      final pidFile = File('${dir.path}/pid');
      if (pidFile.existsSync()) {
        final pid = int.tryParse(pidFile.readAsStringSync().trim());
        if (pid != null) Process.killPid(pid, ProcessSignal.sigkill);
      }
      expect(out.truncated, isTrue);
      expect(out.exitCode, isNull);
      expect(took, lessThan(const Duration(milliseconds: 700)), reason: 'took $took for a 200 ms timeout');
    });

    test('stdout over maxBytes: killed, truncated, text up to the limit kept', () async {
      final out = await runner.run(Platform.isWindows ? child('overflow', 'stdout') : ['sh', '-c', 'yes abcdefgh'], maxBytes: 1000, timeout: const Duration(seconds: 5));
      expect(out.truncated, isTrue);
      expect(out.exitCode, isNull);
      expect(out.timedOut, isFalse);
      expect(out.stdout.length, 1000);
      expect(out.stdout, startsWith('abcdefgh\n'));
    });

    test('stdout and stderr are bounded separately', () async {
      // 600 bytes on each stream: within a 1000-byte limit per stream (1200 together)
      final out = await runner.run(
        Platform.isWindows ? child('dual') : ['sh', '-c', r'head -c 600 /dev/zero | tr "\0" a; head -c 600 /dev/zero | tr "\0" b >&2'],
        maxBytes: 1000,
        timeout: const Duration(seconds: 5),
      );
      expect(out.truncated, isFalse);
      expect(out.exitCode, 0);
      expect(out.stdout.length, 600);
      expect(out.stderr.length, 600);
      final noisy = await runner.run(Platform.isWindows ? child('overflow', 'stderr') : ['sh', '-c', 'yes err >&2'], maxBytes: 100, timeout: const Duration(seconds: 5));
      expect(noisy.truncated, isTrue);
      expect(noisy.stderr.length, 100);
      expect(noisy.stdout, '');
    });

    test('start failure is returned, never thrown', () async {
      final out = await runner.run(['/nonexistent/program-xyz']);
      expect(out.exitCode, isNull);
      expect(out.startError, isA<ProcessException>());
      final none = await runner.run(const []);
      expect(none.startError, isA<ArgumentError>());
    });

    test('environment: overlay by default, only the given one without the parent', () async {
      final overlay = await runner.run(Platform.isWindows ? child('env', 'KIT_X', 'USERPROFILE') : ['sh', '-c', r'printf "%s|%s" "$KIT_X" "$HOME"'], environment: {'KIT_X': '1'});
      expect(overlay.stdout, '1|${Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME']}');
      final alone = await runner.run(
        Platform.isWindows ? child('env', 'KIT_X', 'USERPROFILE') : ['/bin/sh', '-c', r'printf "%s|%s" "$KIT_X" "$HOME"'],
        environment: {'KIT_X': '2'},
        includeParentEnvironment: false,
      );
      expect(alone.stdout, '2|');
    });

    test('defaults: defaultTimeout and defaultMaxBytes', () async {
      const small = BoundedProcessRunner(defaultTimeout: Duration(milliseconds: 300), defaultMaxBytes: 10);
      expect((await small.run(Platform.isWindows ? child('sleep') : ['sleep', '5'])).timedOut, isTrue);
      expect((await small.run(Platform.isWindows ? child('print', '0123456789abc') : ['sh', '-c', 'echo 0123456789abc'])).truncated, isTrue);
    });

    test('a child keeping the pipes open does not hang the run past the deadline', () async {
      final dir = Directory.systemTemp.createTempSync('kit-pipes-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final pidFile = File('${dir.path}/pid');
      final clock = Stopwatch()..start();
      final out = await runner.run(Platform.isWindows ? child('inherit', pidFile.path) : ['sh', '-c', 'sleep 30 & echo hi'], timeout: const Duration(milliseconds: 800));
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      expect(out.exitCode, 0);
      expect(out.stdout, 'hi\n');
      if (Platform.isWindows) {
        final childPid = int.parse(pidFile.readAsStringSync());
        expect(FakeVoice.running(childPid), isTrue);
        Process.killPid(childPid, ProcessSignal.sigkill);
      }
    });
  });

  group('FakeProcessRunner', () {
    test('scripted by argv, then by program, records calls, unscripted = missing', () async {
      final fake = FakeProcessRunner()
        ..on(['hyprctl', '-j', 'clients'], const RunOutput(exitCode: 0, stdout: '[]'))
        ..prints('gsettings', "'Inter 11'")
        ..onProgram('pacman', (FakeProcessCall c) => RunOutput(exitCode: 1, stdout: c.argv.skip(2).join(' ')));
      expect((await fake.run(['hyprctl', '-j', 'clients'])).stdout, '[]');
      expect((await fake.run(['hyprctl', 'version'])).startError, isA<ProcessException>());
      expect((await fake.run(['/usr/bin/gsettings', 'get', 'x', 'y'], stdin: 'in')).stdout, "'Inter 11'");
      final p = await fake.run(['/usr/bin/pacman', '-Q', 'a', 'b'], timeout: const Duration(seconds: 2), maxBytes: 9);
      expect(p.exitCode, 1);
      expect(p.stdout, 'a b');
      expect(fake.argvs.first, ['hyprctl', '-j', 'clients']);
      expect(fake.calls[2].stdin, 'in');
      expect(fake.calls[3].timeout, const Duration(seconds: 2));
      expect(fake.calls[3].maxBytes, 9);
      expect(() => fake.on(['x'], 'nope'), throwsArgumentError);
      fake.fallback = const RunOutput(exitCode: 7);
      expect((await fake.run(['other'])).exitCode, 7);
    });
  });

  group('hooks take a ProcessRunner', () {
    test('GtkFonts: runner called directly with the bare program, no PATH disk scan', () async {
      final fake = FakeProcessRunner()
        ..on(['gsettings', 'get', 'org.gnome.desktop.interface', 'font-name'], const RunOutput(exitCode: 0, stdout: "'Inter 11'\n"))
        ..on(
          ['gsettings', 'get', 'org.gnome.desktop.interface', 'monospace-font-name'],
          const RunOutput(exitCode: 0, stdout: "'Hack 10'\n"),
        );
      // an empty PATH: the old disk scan would find nothing and never run
      final fonts = GtkFonts(processRunner: fake, environment: const {'PATH': ''});
      expect(await fonts.read(), ('Inter', 'Hack'));
      expect(fake.calls, hasLength(2));
      expect(fake.calls.first.includeParentEnvironment, isFalse);
      expect(fake.calls.first.environment, {'PATH': ''});
      expect(fake.calls.first.maxBytes, 64 * 1024);
    });

    test('GtkFonts: a failing, timed-out or cut-off answer gives no font; the clock caches', () async {
      final clock = FixedClock(DateTime.utc(2026, 12, 9));
      var answer = const RunOutput(exitCode: 1, stdout: "'Inter 11'");
      final fake = FakeProcessRunner()..onProgram('gsettings', (FakeProcessCall _) => answer);
      final fonts = GtkFonts(processRunner: fake, environment: const {}, clock: clock.clock);
      expect(await fonts.read(), (null, null));
      answer = const RunOutput(stdout: "'Inter 11'", timedOut: true);
      clock.advance(const Duration(minutes: 1));
      expect(await fonts.read(), (null, null));
      answer = const RunOutput(stdout: "'Inter 11'", truncated: true);
      clock.advance(const Duration(minutes: 1));
      expect(await fonts.read(), (null, null));
      answer = const RunOutput(exitCode: 0, stdout: "'Inter 11'");
      clock.advance(const Duration(seconds: 10)); // within `every`: cached
      expect(await fonts.read(), (null, null));
      clock.advance(const Duration(minutes: 1));
      expect(await fonts.read(), ('Inter', 'Inter'));
    });

    test('HyprRounding through a ProcessRunner', () async {
      final fake = FakeProcessRunner()
        ..on(['hyprctl', '-j', 'getoption', 'decoration:rounding'], const RunOutput(exitCode: 0, stdout: '{"int": 12}'));
      expect(await HyprRounding(processRunner: fake, environment: const {}).read(), 12);
      expect(fake.calls.single.timeout, const Duration(seconds: 2));
    });

    test('hyprlandSizeNotUsers through a ProcessRunner', () async {
      final fake = FakeProcessRunner()
        ..on(['hyprctl', '-j', 'clients'], const RunOutput(exitCode: 0, stdout: '[{"pid": 11, "floating": false}]'));
      const hypr = {'XDG_CURRENT_DESKTOP': 'Hyprland'};
      expect(await hyprlandSizeNotUsers(environment: hypr, processId: 11, processRunner: fake), isTrue);
      expect(await hyprlandSizeNotUsers(environment: hypr, processId: 12, processRunner: fake), isFalse);
      final failing = FakeProcessRunner(fallback: const RunOutput(exitCode: 0, stdout: '[{"pid": 11}]', truncated: true));
      expect(await hyprlandSizeNotUsers(environment: hypr, processId: 11, processRunner: failing), isFalse);
      expect(await hyprlandSizeNotUsers(environment: const {'XDG_CURRENT_DESKTOP': 'KDE'}, processId: 11, processRunner: fake), isFalse);
      expect(fake.calls, hasLength(2)); // KDE never asks
    });

    test('WindowPlaceKeeper with a ProcessRunner never uses the live Hyprland socket', () async {
      final runtime = await Directory.systemTemp.createTemp('kit-hypr-');
      addTearDown(() => runtime.delete(recursive: true));
      Directory('${runtime.path}/hypr/sig').createSync(recursive: true);
      final server = await ServerSocket.bind(InternetAddress('${runtime.path}/hypr/sig/.socket.sock', type: InternetAddressType.unix), 0);
      addTearDown(server.close);
      var socketAsked = 0;
      server.listen((s) {
        socketAsked++;
        s.listen((_) {
          s.add(utf8.encode('[{"pid": 7, "floating": true, "fullscreen": 0, "at": [999, 999], "size": [10, 10]}]'));
          s.close();
        });
      });
      final env = {
        'XDG_CURRENT_DESKTOP': 'Hyprland',
        'XDG_RUNTIME_DIR': runtime.path,
        'HYPRLAND_INSTANCE_SIGNATURE': 'sig',
      };
      final fake = FakeProcessRunner()
        ..on(
          ['hyprctl', '-j', 'clients'],
          const RunOutput(exitCode: 0, stdout: '[{"pid": 7, "floating": true, "fullscreen": 0, "at": [40, 50], "size": [10, 10]}]'),
        );
      final saved = <(int, int)>[];
      final keeper = WindowPlaceKeeper(
        saved: null,
        save: (x, y) async => saved.add((x, y)),
        environment: env,
        processRunner: fake,
        processId: 7,
      );
      await keeper.sample();
      keeper.dispose();
      expect(saved, [(40, 50)]);
      expect(socketAsked, 0);
      expect(fake.calls.single.timeout, const Duration(seconds: 2));
      expect(fake.calls.single.maxBytes, 4 * 1024 * 1024);

      // a failing hyprctl answer is no place (never parsed)
      final broken = FakeProcessRunner(fallback: const RunOutput(exitCode: 1, stdout: '[{"pid": 7, "at": [1, 2]}]'));
      final none = <(int, int)>[];
      final k2 = WindowPlaceKeeper(saved: null, save: (x, y) async => none.add((x, y)), environment: env, processRunner: broken, processId: 7);
      await k2.sample();
      k2.dispose();
      expect(none, isEmpty);
    });

    test('compat probes: commandOutputRunnerFor keeps okCodes, unknown on timeout/cut-off/start failure', () async {
      final fake = FakeProcessRunner()..onProgram('pacman', const RunOutput(exitCode: 1, stdout: 'cosmic-comp 1:1.12.0-1\n'));
      final found = await probeCompatPacmanPackages(
        packages: const ['cosmic-comp', 'not-installed'],
        processRunner: fake,
        which: (cmd) => '/usr/bin/$cmd',
      );
      expect(found, {'cosmic-comp': '1:1.12.0-1'});
      expect(fake.calls.single.argv, ['/usr/bin/pacman', '-Q', 'cosmic-comp', 'not-installed']);
      expect(fake.calls.single.maxBytes, 256 * 1024);

      for (final bad in const [
        RunOutput(stdout: 'cosmic-comp 1\n', timedOut: true),
        RunOutput(stdout: 'cosmic-comp 1\n', truncated: true),
        RunOutput(exitCode: 2, stdout: 'cosmic-comp 1\n'),
        // a runner that reports a code together with a flag is still unknown
        RunOutput(exitCode: 0, stdout: 'cosmic-comp 1\n', truncated: true),
        RunOutput(exitCode: 0, stdout: 'cosmic-comp 1\n', timedOut: true),
      ]) {
        final f = FakeProcessRunner()..onProgram('pacman', bad);
        expect(await probeCompatPacmanPackages(packages: const ['cosmic-comp'], processRunner: f, which: (c) => '/usr/bin/$c'), isNull, reason: '$bad');
      }
      final missing = FakeProcessRunner();
      expect(await probeCompatPacmanPackages(packages: const ['cosmic-comp'], processRunner: missing, which: (c) => '/usr/bin/$c'), isNull);

      final ldd = FakeProcessRunner()..onProgram('ldd', const RunOutput(exitCode: 0, stdout: '\tlibfoo.so.1 => not found\n'));
      expect(await probeSelfLdd(exePath: '/usr/bin/app', processRunner: ldd, which: (c) => '/usr/bin/$c'), ['libfoo.so.1']);
      final lddFails = FakeProcessRunner()..onProgram('ldd', const RunOutput(exitCode: 1, stdout: '\tlibfoo.so.1 => not found\n'));
      expect(await probeSelfLdd(exePath: '/usr/bin/app', processRunner: lddFails, which: (c) => '/usr/bin/$c'), isNull);

      final any = commandOutputRunnerFor(FakeProcessRunner(fallback: const RunOutput(exitCode: 42, stdout: 'x')));
      expect(await any(['p'], okCodes: const {}), 'x');
      expect(await any(['p']), isNull);
    });
  });
}
