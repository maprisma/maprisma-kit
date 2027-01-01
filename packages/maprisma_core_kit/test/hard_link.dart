import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void createHardLink(String existing, String link) {
  final result = Platform.isWindows
      ? Process.runSync('fsutil.exe', ['hardlink', 'create', p.normalize(link), p.normalize(existing)])
      : Process.runSync('ln', [existing, link]);
  expect(result.exitCode, 0, reason: '${result.stdout} ${result.stderr}');
  expect(File(link).existsSync(), isTrue);
}
