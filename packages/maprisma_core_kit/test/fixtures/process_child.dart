// Standalone executable for Windows process tests. No shell or external tools.
import 'dart:io';

Future<void> main(List<String> args) async {
  switch (args.first) {
    case 'streams':
      stdout.write('out\n');
      stderr.write('err\n');
      exitCode = 3;
    case 'cat':
      await stdout.addStream(stdin);
    case 'print':
      stdout.write(args[1]);
      if (args.length > 2) exitCode = int.parse(args[2]);
    case 'exit':
      return;
    case 'sleep':
      if (args.length > 1) File(args[1]).writeAsStringSync('$pid');
      sleep(const Duration(seconds: 5));
    case 'delayed':
      sleep(const Duration(milliseconds: 700));
      stdout.write('done');
    case 'dual':
      stdout.write('a' * 600);
      stderr.write('b' * 600);
    case 'env':
      final env = Platform.environment;
      stdout.write('${env[args[1]]}|${env[args[2]] ?? ''}');
    case 'overflow':
      final sink = args[1] == 'stderr' ? stderr : stdout;
      sink.write('abcdefgh\n' * 1024);
      await sink.flush();
      sleep(const Duration(seconds: 5));
    case 'inherit':
      final child = await Process.start(Platform.resolvedExecutable, ['sleep'], mode: ProcessStartMode.inheritStdio);
      File(args[1]).writeAsStringSync('${child.pid}');
      if (args.length > 2) {
        stdout.write('x' * 1024);
        await stdout.flush();
        sleep(const Duration(seconds: 5));
      } else {
        stdout.write('hi\n');
        await stdout.flush();
        exit(0);
      }
    default:
      throw ArgumentError(args.first);
  }
}
